import Foundation
import simd

/// Everything the main actor would otherwise derive from a freshly loaded FEDERATION's file list before the board
/// can draw — computed off the main actor in the load (or watcher) task and adopted by `AppModel` into its memos.
///
/// On a 506,894-file Chromium checkout, landing the load cost 6.1 s of main-actor work: the Files tree, the
/// skip-filtered and noise-adjusted file lists, the whole-board treemap, the structural islands and their offsets.
/// None of it needs the main actor — each is a pure function of the file list plus three settings (the repo's two
/// skip-override sets and the noise display) — so the task that loaded the files computes it, and the model
/// adopts it only if those settings and the file array are exactly the ones it was built from. On any mismatch
/// it is simply not adopted and the model computes as before: a seed can make the board ready sooner, never wrong.
struct LayoutSeed {
    let files: [FileEntry]                 // the loaded array — adoption requires this exact list
    let excludedDirs: Set<String>
    let includedDirs: Set<String>
    let noiseDisplay: NoiseDisplay
    let tree: [FileTreeNode]
    let displayRepo: RepoModel
    let globalTreemap: GlobalTreemap?
    let structural: BasePartition          // the plain folder partition
    let opened: Set<String>                // the folders opened in `partition`
    let partition: BasePartition           // `structural` with `opened` opened — the board's islands
    /// The island offsets for the common case — islands mode, no user slabs / pins / zones — or nil.
    let islandOffsets: [String: SIMD2<Float>]?

    static func build(repo: RepoModel, excludedDirs: Set<String>, includedDirs: Set<String>,
                      noiseDisplay: NoiseDisplay, islands: Bool, opened: Set<String> = [],
                      skipPerFileLayout: Bool = false) -> LayoutSeed {
        let analysis = AppModel.analysisRepo(of: repo, excludedDirs: excludedDirs, includedDirs: includedDirs)
        let display = AppModel.displayRepo(of: analysis, noise: noiseDisplay)
        let treemap: GlobalTreemap? = skipPerFileLayout ? nil : GlobalTreemap(repo: display)
        let structural = BaseClustering.structural(files: analysis.files.map { (path: $0.path, weight: $0.loc) })
        let partition = opened.isEmpty ? structural
            : BaseClustering.openFolders(structural, opened: opened, weight: AppModel.locByPath(analysis))
        let offsets: [String: SIMD2<Float>]? = (islands && !skipPerFileLayout && treemap != nil)
            ? BoardLayout.baseFileOffsets(repo: display, baseByFile: partition.baseByFile, slabZones: [:], centers: treemap!.centers)
            : nil
        return LayoutSeed(files: repo.files, excludedDirs: excludedDirs, includedDirs: includedDirs,
                          noiseDisplay: noiseDisplay, tree: FileTree.buildForUI(from: repo.files), displayRepo: display,
                          globalTreemap: treemap, structural: structural, opened: opened, partition: partition,
                          islandOffsets: offsets)
    }
}

/// A federation's import links, resolved off the main actor where the analysis landed: the directed import edges
/// (`AppModel.directedFileEdges`) and the base partition with its links bundled (`AppModel.basePartition`). On
/// Chromium this is 2.4 s — 1.17M includes — that used to run on the main actor the moment analysis arrived.
struct FederationLinks {
    let edges: [(from: String, to: String, w: Int)]
    let partition: BasePartition

    static func resolve(imports: [String: [ImportSpec]], structural: BasePartition) -> FederationLinks {
        // The structural partition assigns every file of the analysis repo, so its keys ARE the known files.
        let edges = BaseClustering.importEdges(imports, knownFiles: Set(structural.baseByFile.keys))
        return FederationLinks(edges: edges, partition: BasePartition(
            bases: structural.bases, links: BaseClustering.bundleLinks(edges, assignment: structural.baseByFile),
            baseByFile: structural.baseByFile))
    }
}

extension BasePartition {
    /// The partition without its links — what a structural partition IS before imports are bundled onto it.
    var structuralCore: BasePartition { BasePartition(bases: bases, links: [], baseByFile: baseByFile) }
}
