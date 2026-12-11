// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import TestSupport
@testable import VerbinalCode

/// File ▸ Add Architecture to This Repository…: a blueprint for the repository that is open, saved in it. No new
/// folder, no git repository, no commit; a blueprint file already there is never replaced.
@MainActor
final class AddArchitectureTests: XCTestCase {
    private var root: String!

    override func setUp() async throws {
        root = try TempDir.make("verbinal-addarch-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }

    private func model(_ label: String, at dir: String) -> AppModel {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m = AppModel(defaults: ephemeralDefaults(label),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: dir + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: dir, name: label)
        m.repo = RepoModel(root: dir, files: [FileEntry(path: "src/Main.swift", loc: 12, bytes: 180)])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.workDidChangeByApp()
        return m
    }

    private func succeeded(_ r: Result<Void, AppModel.AddArchitectureFailure>) -> Bool {
        if case .success = r { return true }
        return false
    }

    private func file(_ dir: String) -> String { (dir as NSString).appendingPathComponent(BlueprintStore.path) }

    func testABlankArchitectureIsSavedInTheOpenRepositoryAndNamedAfterIt() throws {
        let dir = root + "/shop"
        let m = model("addarch-blank", at: dir)
        XCTAssertTrue(m.canAddArchitectureToRepository)

        XCTAssertTrue(succeeded(m.addArchitectureToRepository(name: "  ", summary: " Sells things ", example: false)))

        let g = try XCTUnwrap(m.blueprint)
        XCTAssertEqual(g.project.name, "shop", "an empty name falls back to the repository's folder")
        XCTAssertEqual(g.project.summary, "Sells things")
        XCTAssertTrue(g.nodes.isEmpty, "a blank canvas")
        XCTAssertEqual(BlueprintStore.load(root: dir).graph, g, "the plan is the repository's own file")
        XCTAssertEqual(m.blueprintLayer, .blueprint, "the board turns to the Blueprint layer, as for a new project")
        XCTAssertFalse(m.canAddArchitectureToRepository, "one architecture per repository")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/.git"), "no git repository is made")
    }

    func testTheSignUpExampleTakesTheGivenNameAndPurpose() throws {
        let dir = root + "/onboarding"
        let m = model("addarch-example", at: dir)

        XCTAssertTrue(succeeded(m.addArchitectureToRepository(name: "account-onboarding", summary: "Sign people up", example: true)))

        let g = try XCTUnwrap(m.blueprint)
        XCTAssertEqual(g.project.name, "account-onboarding")
        XCTAssertEqual(g.project.summary, "Sign people up")
        XCTAssertEqual(Set(g.nodes.map(\.id)), Set(BlueprintExamples.signup.nodes.map(\.id)))
        XCTAssertEqual(BlueprintStore.load(root: dir).graph, g)
    }

    func testABlueprintFileAlreadyThereIsNeverReplacedEvenWhenItCannotBeRead() throws {
        let dir = root + "/broken"
        let m = model("addarch-broken", at: dir)
        try FileManager.default.createDirectory(atPath: (file(dir) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let broken = Data("{ not json".utf8)
        try broken.write(to: URL(fileURLWithPath: file(dir)))

        XCTAssertFalse(m.canAddArchitectureToRepository, "the menu item is off while the file is there")
        guard case .failure(.alreadyHasOne(let problem)) = m.addArchitectureToRepository(name: "broken", summary: "", example: false) else {
            return XCTFail("a repository with a blueprint file is refused")
        }
        XCTAssertNotNil(problem, "the refusal says what is wrong with the file")
        XCTAssertNil(m.blueprint)
        XCTAssertEqual(FileManager.default.contents(atPath: file(dir)), broken, "the person's file is untouched")
    }

    func testClearingKeepsTheNameAndEmptiesTheRest() throws {
        let dir = root + "/clear"
        let m = model("addarch-clear", at: dir)
        XCTAssertFalse(m.canClearBlueprint, "no blueprint: nothing to clear")
        XCTAssertTrue(succeeded(m.addArchitectureToRepository(name: "onboarding", summary: "Sign people up", example: true)))
        XCTAssertTrue(m.canClearBlueprint)
        XCTAssertTrue(m.blueprintContentsSummary?.contains("parts") ?? false)

        XCTAssertTrue(m.clearBlueprint())

        let g = try XCTUnwrap(m.blueprint, "an empty blueprint, not none: its cue offers to start again")
        XCTAssertTrue(g.nodes.isEmpty && g.edges.isEmpty && g.containers.isEmpty && g.flows.isEmpty)
        XCTAssertEqual(g.project.name, "onboarding")
        XCTAssertEqual(g.project.summary, "Sign people up")
        XCTAssertEqual(BlueprintStore.load(root: dir).graph, g, "the file holds the empty blueprint")
        XCTAssertFalse(m.canClearBlueprint)
        XCTAssertFalse(m.clearBlueprint(), "nothing left to clear")
        XCTAssertTrue(m.canSuggestBlueprint == (m.basePartition.bases.contains { $0.rootPath != nil }))
    }

    func testNothingHappensWithoutAnOpenRepository() {
        let m = model("addarch-none", at: root + "/none")
        m.repo = nil
        XCTAssertFalse(m.canAddArchitectureToRepository)
        guard case .failure(.noRepository) = m.addArchitectureToRepository(name: "x", summary: "", example: false) else {
            return XCTFail("refused: no repository")
        }
        XCTAssertNil(m.blueprint)
    }
}
