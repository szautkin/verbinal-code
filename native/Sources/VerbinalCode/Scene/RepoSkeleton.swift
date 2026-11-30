import Foundation

/// Tier 0 — the repo's SHAPE, on screen before a single file is read.
///
/// Opening a huge checkout used to show nothing until the full load had read every file to count its lines
/// (13.4 s for Chromium's 506,894 files) and the board had been built from all of them. But the islands of a
/// federation are a pure function of the file listing and its sizes (`BaseClustering.structural`), and git's
/// index holds both: one `ls-files --debug`, 0.26 s. So the load paints this first — every island as a bare
/// slab, sized by its share of the repo's bytes, with its name — and the real board replaces it when the load
/// lands. Its islands are the real board's islands: same partition function, same ids.
///
/// The board is built by the ordinary `BoardScene` from a handful of STAND-IN files per island (never the
/// 506,894 real ones — that build alone is seconds). An island's footprint is the packed area of its files, and
/// a single stand-in carrying a whole island's weight would hit the per-file size clamp (15% of the board), so
/// each island gets stand-ins in proportion to its share. The stand-ins exist only inside this builder: the
/// preview's picks are cleared (nothing to hover or select), and no other surface ever sees them.
struct RepoSkeleton {
    let root: String
    /// Files the preview covers (the index entries the cap and the skip policy keep).
    let fileCount: Int
    let partition: BasePartition
    let board: BuiltBoard

    /// Stand-ins across the whole board, split by share; each island gets at least one and at most the cap.
    static let standInBudget = 2_000
    static let maxStandInsPerIsland = 400

    static func build(root: String, entries: [(path: String, size: Int)], plateShape: PlateShape = .octagon,
                      isExcluded: (String) -> Bool = { _ in false }) -> RepoSkeleton {
        let kept = entries.filter { !isExcluded($0.path) }
        let partition = BaseClustering.structural(files: kept.map { (path: $0.path, weight: $0.size) })
        let total = max(1, partition.bases.reduce(0) { $0 + $1.loc })   // a base's `loc` is Σ its weights — bytes here

        var standIns: [FileEntry] = []
        var baseOf: [String: String] = [:]
        var captions: [String: String] = [:]
        for b in partition.bases {
            let share = Double(b.loc) / Double(total)
            let n = min(maxStandInsPerIsland, max(1, Int((share * Double(standInBudget)).rounded())))
            // Floored at a sliver of the whole: a 3-file, 192-byte island next to 2 MB stand-ins otherwise gets a
            // degenerate layout cell and no slab at all. Tiny islands render at the minimum plate size anyway, so
            // the floor only guarantees that every island in the partition is on the map.
            let each = max(1, b.loc / n, total / (standInBudget * 20))
            let prefix = b.rootPath.map { $0 + "/" } ?? ""
            for i in 0..<n {
                let path = prefix + "·tier0-\(i)"
                standIns.append(FileEntry(path: path, loc: each, bytes: 0))
                baseOf[path] = b.id
            }
            if !b.name.isEmpty { captions[b.id] = b.name }
        }
        standIns.sort { $0.path < $1.path }   // the loader's order, so the layout is deterministic
        let repo = RepoModel(root: root, files: standIns)
        let offsets = BoardLayout.baseFileOffsets(repo: repo, baseByFile: baseOf, slabZones: [:]) ?? [:]
        var board = BoardScene.build(BoardBuildRequest(
            repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
            offsets: offsets, platesActive: true, plateShape: plateShape, plateAutoCaptions: captions,
            baseOf: baseOf, collapsedBases: Set(partition.bases.map(\.id)), mode: .file))
        board.picks = []
        board.pickIsland = []
        return RepoSkeleton(root: root, fileCount: kept.count, partition: partition, board: board)
    }
}
