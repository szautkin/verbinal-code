import Foundation

/// Every directory implied by a set of repo-relative file paths — exactly the folders `FileTree` creates, one
/// per proper path prefix — with each directory's SUBTREE weight and file count and its child directories.
///
/// Built once in O(files × depth). It exists so `BaseClustering`'s split/prune loops can price a candidate
/// partition from directory totals instead of re-walking every file for every candidate: the per-file walk was
/// O(files × bases) per pass, which on a 506,894-file checkout is the difference between a structure-only
/// partition you can compute on the way to the first paint and one you cannot.
///
/// Paths are the git listing's normalized form (no empty components, no leading `/`).
struct DirectoryIndex {
    /// Σ weight, floored at 1 — the share denominator, exactly as the per-file sum always was.
    let totalWeight: Int
    let fileCount: Int
    /// Top-level directories, sorted.
    let topDirs: [String]

    private let rawTotal: Int
    private let subtreeWeight: [String: Int]
    private let subtreeFiles: [String: Int]
    private let childDirs: [String: [String]]   // sorted
    private let parentDir: [String: String]

    init(files: [String], weight: [String: Int]) {
        var sw: [String: Int] = [:], sf: [String: Int] = [:]
        var kids: [String: Set<String>] = [:], parent: [String: String] = [:]
        var top = Set<String>()
        var total = 0
        for f in files {
            let w = weight[f] ?? 0
            total += w
            var prev: String?
            var from = f.startIndex
            while let slash = f[from...].firstIndex(of: "/") {
                let dir = String(f[..<slash])
                sw[dir, default: 0] += w
                sf[dir, default: 0] += 1
                if let p = prev {
                    if parent[dir] == nil { parent[dir] = p; kids[p, default: []].insert(dir) }
                } else {
                    top.insert(dir)
                }
                prev = dir
                from = f.index(after: slash)
            }
        }
        rawTotal = total
        totalWeight = max(1, total)
        fileCount = files.count
        topDirs = top.sorted()
        subtreeWeight = sw
        subtreeFiles = sf
        childDirs = kids.mapValues { $0.sorted() }
        parentDir = parent
    }

    /// The immediate child directories of `dir`, sorted.
    func children(of dir: String) -> [String] { childDirs[dir] ?? [] }

    /// Σ weight of every directory's subtree (0 for an unknown directory).
    func subtree(_ dir: String) -> Int { subtreeWeight[dir] ?? 0 }

    /// The weight each base OWNS — a file belongs to its deepest containing base dir, and a file under none
    /// of them to the root catch-all — keyed by base id (`base:<dir>` / `BaseClustering.rootBaseID`), with an
    /// entry only for an owner of at least one file. Identical to summing per file, computed from directory
    /// totals: each base's subtree, minus the subtrees of the bases nested directly beneath it.
    func ownedWeight(_ baseDirs: Set<String>) -> [String: Int] {
        var weight: [String: Int] = [:], count: [String: Int] = [:]
        var claimedWeight = 0, claimedFiles = 0   // under SOME base — the rest is the root's
        for d in baseDirs {
            guard let w = subtreeWeight[d], let c = subtreeFiles[d] else { continue }
            weight[d, default: 0] += w
            count[d, default: 0] += c
            var p = parentDir[d]
            while let q = p, !baseDirs.contains(q) { p = parentDir[q] }
            if let owner = p {
                weight[owner, default: 0] -= w
                count[owner, default: 0] -= c
            } else {
                claimedWeight += w
                claimedFiles += c
            }
        }
        var out: [String: Int] = [:]
        for (d, c) in count where c > 0 { out["base:" + d] = weight[d] ?? 0 }
        if fileCount - claimedFiles > 0 { out[BaseClustering.rootBaseID] = rawTotal - claimedWeight }
        return out
    }

    /// The base id owning `file`: its deepest ancestor directory in `baseDirs`, else the root catch-all.
    static func owner(of file: String, in baseDirs: Set<String>) -> String {
        var end = file.endIndex
        while let slash = file[..<end].lastIndex(of: "/") {
            let dir = String(file[..<slash])
            if baseDirs.contains(dir) { return "base:" + dir }
            end = slash
        }
        return BaseClustering.rootBaseID
    }
}
