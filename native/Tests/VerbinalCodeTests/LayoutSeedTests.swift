import XCTest
import TestSupport
@testable import VerbinalCode

/// The federation layout and import links are computed OFF the main actor (`LayoutSeed`, `FederationLinks`) and
/// adopted into the model's memos. An optimisation only: a seeded model must draw exactly what an unseeded one
/// computes, and a seed built for other settings, or links resolved for another file list, must not be adopted.
@MainActor
final class LayoutSeedTests: XCTestCase {

    /// Just past the federation threshold. `.txt` so no extractor opens anything when `setRepo` starts analysis.
    private func federation(_ extra: Int = 0) -> RepoModel {
        let n = AppModel.aggregateAboveFiles + 1 + extra
        var files: [FileEntry] = []
        files.reserveCapacity(n)
        for i in 0..<n { files.append(FileEntry(path: "d\(i % 23)/s\(i % 5)/f\(i).txt", loc: 5 + i % 70, bytes: 300)) }
        files.append(FileEntry(path: ".github/ci.yml", loc: 3, bytes: 90))   // default-skipped: the seed must skip it too
        return RepoModel(root: "/r-seed", files: files)
    }
    private func seed(for r: RepoModel, _ m: AppModel, noise: NoiseDisplay? = nil) -> LayoutSeed {
        LayoutSeed.build(repo: r, excludedDirs: m.overlay.excludedDirs, includedDirs: m.overlay.includedDirs,
                         noiseDisplay: noise ?? m.noiseDisplay, islands: m.basesMode && !m.galaxyMode)
    }

    func testASeededRepoDrawsExactlyWhatAnUnseededOneComputes() {
        let r = federation()
        let seeded = AppModel(defaults: ephemeralDefaults("seed-a"))
        seeded.setRepo(r, watch: false, seed: seed(for: r, seeded))
        seeded.analysisTask?.cancel()
        XCTAssertTrue(seeded.lastSeedAdopted, "built for these exact settings → adopted")

        let computed = AppModel(defaults: ephemeralDefaults("seed-b"))
        computed.setRepo(r, watch: false)
        computed.analysisTask?.cancel()
        XCTAssertFalse(computed.lastSeedAdopted)

        XCTAssertEqual(seeded.tree.map(\.id), computed.tree.map(\.id))
        XCTAssertEqual(seeded.displayRepo?.files, computed.displayRepo?.files)
        XCTAssertEqual(seeded.globalTreemap?.centers, computed.globalTreemap?.centers)
        XCTAssertEqual(seeded.basePartition, computed.basePartition)
        XCTAssertEqual(seeded.memberFileOffsets(), computed.memberFileOffsets(),
                       "bit-identical — this caught island positions summed in Dictionary order")
        XCTAssertFalse(seeded.displayRepo?.files.contains { $0.path.hasPrefix(".github/") } ?? true)
    }

    /// A seed captured under different settings than the repo turns out to have (here: another noise display)
    /// is not adopted — and the model then simply computes, correctly.
    func testASeedForOtherSettingsIsNotAdopted() {
        let r = federation()
        let m = AppModel(defaults: ephemeralDefaults("seed-c"))
        let other: NoiseDisplay = m.noiseDisplay == .real ? .hidden : .real
        m.setRepo(r, watch: false, seed: seed(for: r, m, noise: other))
        m.analysisTask?.cancel()
        XCTAssertFalse(m.lastSeedAdopted)
        XCTAssertEqual(m.displayRepo?.files, AppModel.displayRepo(of: m.analysisRepo!, noise: m.noiseDisplay).files)

        let different = federation(3)   // a seed of ANOTHER file list
        let n = AppModel(defaults: ephemeralDefaults("seed-d"))
        n.setRepo(r, watch: false, seed: seed(for: different, n))
        n.analysisTask?.cancel()
        XCTAssertFalse(n.lastSeedAdopted)
    }

    /// With NO structural partition cached (a load whose seed was not adopted), links resolved over one computed
    /// off-main from the same inputs install it as the board's — and equal what the model computes itself.
    func testLinksBringTheirPartitionWhenNoneIsCached() {
        let r = federation()
        let imports: [String: [ImportSpec]] = ["d0/s0/f0.txt": [.init(module: "../../d1/s1/f1.txt", isExternal: false)]]
        let m = AppModel(defaults: ephemeralDefaults("seed-g"))
        m.setRepo(r, watch: false)                    // no seed, and nothing has asked for the partition yet
        m.analysisTask?.cancel()
        let inputs = m.federationKey
        let offMain = BaseClustering.structural(files: AppModel.analysisRepo(of: r, excludedDirs: [], includedDirs: [])
            .files.map { (path: $0.path, weight: $0.loc) })
        m.importsByFile = imports
        m.seedFederationLinks(FederationLinks.resolve(imports: imports, structural: offMain), resolvedFor: inputs)

        let reference = AppModel(defaults: ephemeralDefaults("seed-h"))
        reference.setRepo(r, watch: false)
        reference.analysisTask?.cancel()
        reference.importsByFile = imports
        XCTAssertEqual(m.basePartition, reference.basePartition)
        XCTAssertEqual(m.basePartition.links.map { "\($0.from)>\($0.to)" }, ["base:d0>base:d1"])
    }

    /// A launch (or switch) into a repo captures that repo's SAVED skip overrides before its load leaves the main
    /// actor — the in-repo overlay first, else the project's private copy — without activating anything.
    func testPeekReadsTheTargetReposSkipOverridesWithoutActivatingIt() throws {
        let storeRoot = URL(fileURLWithPath: try TempDir.make("verbinal-peek-store-"))
        let repoA = try TempDir.make("verbinal-peek-a-"), repoB = try TempDir.make("verbinal-peek-b-")
        addTeardownBlock { for d in [storeRoot.path, repoA, repoB] { try? FileManager.default.removeItem(atPath: d) } }
        let ps = ProjectStore(store: FileMetaRepoStore(root: storeRoot))
        XCTAssertNil(ps.peekSkipSets(repoRoot: repoA), "unknown repo, no in-repo overlay → unknowable")

        ps.activate(repoRoot: repoA, name: "a")       // a project with a SAVED private overlay
        var saved = SceneOverlay(); saved.excludedDirs = ["third_party"]; saved.includedDirs = [".github"]
        ps.saveOverlay(saved)
        ps.activate(repoRoot: repoB, name: "b")       // …then the user moved on to another repo
        let peeked = try XCTUnwrap(ps.peekSkipSets(repoRoot: repoA))
        XCTAssertEqual(peeked.excluded, ["third_party"])
        XCTAssertEqual(peeked.included, [".github"])
        XCTAssertEqual(ps.current?.repoRoot, repoB, "peeking does not activate")

        var committed = SceneOverlay(); committed.excludedDirs = ["out"]      // the in-repo overlay wins
        XCTAssertTrue(ps.repoStore.save(committed, root: repoA))
        XCTAssertEqual(ps.peekSkipSets(repoRoot: repoA)?.excluded, ["out"])
    }

    /// Links resolved off-main are installed for the analysis they were resolved for — and equal what the model
    /// computes itself; resolved for a file list that has since changed, they are dropped.
    func testFederationLinksInstallOnlyForTheirFileList() {
        let r = federation()
        let imports: [String: [ImportSpec]] = ["d0/s0/f0.txt": [.init(module: "../../d1/s1/f1.txt", isExternal: false)],
                                               "d2/s2/f2.txt": [.init(module: "../../d0/s0/f0.txt", isExternal: false)]]
        let m = AppModel(defaults: ephemeralDefaults("seed-e"))
        m.setRepo(r, watch: false, seed: seed(for: r, m))
        m.analysisTask?.cancel()
        let inputs = m.federationKey
        let links = FederationLinks.resolve(imports: imports, structural: m.basePartition.structuralCore)
        m.importsByFile = imports
        m.seedFederationLinks(links, resolvedFor: inputs)

        let reference = AppModel(defaults: ephemeralDefaults("seed-f"))
        reference.setRepo(r, watch: false)
        reference.analysisTask?.cancel()
        reference.importsByFile = imports
        XCTAssertEqual(m.basePartition, reference.basePartition, "installed links = the model's own computation")
        XCTAssertEqual(Set(m.basePartition.links.map { "\($0.from)>\($0.to)" }), ["base:d0>base:d1", "base:d2>base:d0"])

        m.repo = federation(5)                          // the file list moved on
        m.importsByFile = imports
        m.seedFederationLinks(links, resolvedFor: inputs)
        XCTAssertEqual(m.basePartition.structuralCore.baseByFile.count, m.analysisRepo?.files.count,
                       "stale links were not installed — the partition is of the NEW list")
        XCTAssertEqual(m.basePartition.structuralCore.baseByFile.count, AppModel.aggregateAboveFiles + 6)
    }
}
