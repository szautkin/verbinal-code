import AppKit
import SwiftUI
import XCTest
@testable import VerbinalCode

/// E: Verbinal's activity bar — the registry, the feeds from the app's own reports, the tools, the bar.
@MainActor
final class ActivityTests: XCTestCase {
    func testATaskReportsWhereItIsAndHowItEnded() {
        let registry = TaskRegistry()
        let h = registry.begin(.load, "Opening glaciarius", by: .person)
        h.stage("Resolving call graph")
        h.count(120, of: 288)
        XCTAssertEqual(ActivitySummary.line(registry.tasks), "Opening glaciarius — Resolving call graph, 120 of 288")
        XCTAssertEqual(registry.runningCount, 1)
        h.succeed("288 files")
        XCTAssertEqual(registry.task(h.id)?.progress, .succeeded)
        XCTAssertEqual(registry.task(h.id)?.countText, "288 of 288", "a task that succeeded did all of it")
        XCTAssertEqual(ActivitySummary.line(registry.tasks), "Idle")
        h.fail("too late")   // a finished task stays as it ended
        XCTAssertEqual(registry.task(h.id)?.progress, .succeeded)
    }

    func testAFailureKeepsItsReasonAndRetryTriesItAgain() {
        let registry = TaskRegistry()
        var tried: Initiator?
        let h = registry.begin(.load, "Opening x", by: .person)
        h.fail("Couldn’t open that folder — it has no readable files")
        XCTAssertNotNil(registry.retry(h.id, by: .person), "nothing offered a retry: it says so")
        let again = registry.begin(.load, "Opening x", by: .person)
        XCTAssertTrue(registry.task(again.id)?.isAgain == true, "a task repeating a failed one says so")
        again.fail("still nothing")
        again.offerRetry { tried = $0 }
        XCTAssertEqual(registry.task(again.id)?.canRetry, true, "offered after the failure: Retry shows")
        XCTAssertEqual(ActivitySummary.failures(registry.tasks), "2 failed")
        XCTAssertNil(registry.retry(again.id, by: .assistant))
        XCTAssertEqual(tried, .assistant)
        XCTAssertEqual(registry.task(again.id)?.canRetry, false, "once")
        XCTAssertEqual(ActivitySummary.describe(registry.task(again.id)!).detail, "still nothing")
    }

    func testOnlyWhatCanWaitPauses() {
        let registry = TaskRegistry()
        let fixed = registry.begin(.load, "Opening x", by: .person)
        XCTAssertEqual(registry.pause(fixed.id, by: .assistant), "Opening x cannot be paused")
        var paused = false
        let waits = registry.begin(.history, "Reading history", by: .app)
        waits.offerPause(pause: { _ in paused = true }, resume: { _ in paused = false })
        XCTAssertNil(registry.pause(waits.id, by: .assistant, why: "The person is presenting."))
        XCTAssertTrue(paused)
        XCTAssertEqual(registry.task(waits.id)?.pause?.cause.why, "The person is presenting.")
        XCTAssertEqual(ActivitySummary.line(registry.tasks), "Opening x · 1 paused")
        XCTAssertNil(registry.resume(waits.id, by: .person))
        XCTAssertFalse(paused)
    }

    func testTheRegistryKeepsTheNewestAndClearsTheFinished() {
        let registry = TaskRegistry()
        for i in 0..<(TaskRegistry.maxTasks + 5) { registry.begin(.analysis, "t\(i)", by: .app).succeed() }
        XCTAssertEqual(registry.tasks.count, TaskRegistry.maxTasks)
        XCTAssertEqual(registry.tasks.last?.label, "t\(TaskRegistry.maxTasks + 4)")
        let running = registry.begin(.load, "running", by: .person)
        registry.clearFinished()
        XCTAssertEqual(registry.tasks.map(\.id), [running.id])
    }

    func testWhoStartedItFollowsTheAssistantsCall() {
        let registry = TaskRegistry()
        let events = AppEvents()
        registry.currentInitiator = { events.assistantIsActing ? (.assistant, Cause(agent: events.actingAgent)) : (.person, Cause()) }
        let mine = registry.begin(.load, "mine")
        let theirs = events.duringAssistantCall(agent: "Claude") { registry.begin(.load, "theirs") }
        XCTAssertEqual(registry.task(mine.id)?.startedBy, .person)
        XCTAssertEqual(registry.task(theirs.id)?.startedBy, .assistant)
        XCTAssertEqual(registry.task(theirs.id)?.cause.agent, "Claude")
    }

    func testALoadIsOneTaskFromOpeningToItsEndAndAFailedOneReopens() async throws {
        let registry = TaskRegistry()
        let feeds = ActivityFeeds(registry: registry)
        var reopened: (String, Initiator)?
        feeds.reopen = { reopened = ($0, $1) }
        feeds.appEvent(.init(line: "Opening qa-repo…", tag: "repoLoading", who: .app, subject: "/tmp/qa-repo"))
        feeds.progress(AppModel.BuildProgress(phase: .analyzing, done: 3, total: 10))
        let task = try XCTUnwrap(registry.tasks.last)
        XCTAssertEqual(task.label, "Opening qa-repo")
        XCTAssertEqual(task.kind, .load)
        XCTAssertEqual(task.stage, "Analyzing files")
        XCTAssertEqual(task.countText, "3 of 10")
        feeds.progress(nil)
        feeds.appEvent(.init(line: "Couldn’t open that folder — no readable files", tag: "repoFailed", who: .app))
        try await Task.sleep(nanoseconds: 50_000_000)   // the clearing's completion, a turn later, must not win
        XCTAssertEqual(registry.task(task.id)?.progress, .failed)
        XCTAssertEqual(registry.task(task.id)?.message, "Couldn’t open that folder — no readable files")
        XCTAssertNil(registry.retry(task.id, by: .assistant))
        XCTAssertEqual(reopened?.0, "/tmp/qa-repo")
        XCTAssertEqual(reopened?.1, .assistant, "an assistant's retry: no alert nobody can dismiss")

        feeds.appEvent(.init(line: "Opening qa-repo…", tag: "repoLoading", who: .app, subject: "/tmp/qa-repo"))
        feeds.progress(AppModel.BuildProgress(phase: .reading))
        feeds.progress(nil)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(registry.tasks.last?.progress, .succeeded)
        XCTAssertEqual(registry.tasks.last?.isAgain, true)
    }

    func testTheToolsAnswerTheBar() throws {
        let registry = TaskRegistry()
        registry.begin(.load, "Opening a", by: .person).succeed("12 files")
        let failed = registry.begin(.load, "Opening b", by: .assistant, cause: Cause(agent: "Claude"))
        failed.fail("no readable files")
        failed.offerRetry { _ in }
        let list = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(ActivityTools.list(registry, limit: nil).utf8)) as? [String: Any])
        XCTAssertEqual(list["failed"] as? Int, 1)
        let tasks = list["tasks"] as? [[String: Any]] ?? []
        XCTAssertEqual(tasks.first?["label"] as? String, "Opening b", "newest first")
        XCTAssertEqual(tasks.first?["agent"] as? String, "Claude")
        XCTAssertEqual(tasks.first?["retryable"] as? Bool, true)
        XCTAssertEqual(tasks.first?["message"] as? String, "no readable files")
        XCTAssertTrue(ToolOutcome.isFailure(ActivityTools.status(registry, id: 999)))
        XCTAssertTrue(ToolOutcome.isFailure(ActivityTools.act(registry, "pause", id: failed.id, why: nil)), "a finished task does not pause")
        XCTAssertFalse(ToolOutcome.isFailure(ActivityTools.act(registry, "retry", id: failed.id, why: nil)))
    }

    /// The bar and its list draw (VERBINAL_SETTINGS_PNG=dir keeps the images).
    func testTheBarAndItsListDraw() throws {
        let registry = TaskRegistry()
        registry.begin(.load, "Opening glaciarius", by: .person).succeed("288 files")
        let failed = registry.begin(.load, "Opening scratch", by: .assistant, cause: Cause(agent: "Claude"))
        failed.fail("Couldn’t open that folder — “scratch” has no readable files to show.")
        failed.offerRetry { _ in }
        let running = registry.begin(.analysis, "Analysing glaciarius", by: .app)
        running.stage("Resolving call graph"); running.count(120, of: 288)
        for (name, view, height) in [("activity-bar", AnyView(ActivityStatusBar(registry: registry)), 24.0),
                                     ("activity-list", AnyView(ActivityList(registry: registry)), 300.0)] {
            let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
            host.frame = NSRect(x: 0, y: 0, width: name == "activity-bar" ? 700 : 420, height: height)
            host.appearance = NSAppearance(named: .darkAqua)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            if let keep = ProcessInfo.processInfo.environment["VERBINAL_SETTINGS_PNG"], let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: keep).appendingPathComponent("\(name).png"))
            }
        }
        XCTAssertEqual(ActivitySummary.line(registry.tasks), "Analysing glaciarius — Resolving call graph, 120 of 288")
    }
}
