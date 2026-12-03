import AppKit
import SwiftUI
import XCTest
@testable import VerbinalCode

/// The Terms of Use acceptance — Verbinal's LegalAgreementServiceTests (canfar-mac), for this app.
@MainActor
final class LegalAgreementServiceTests: XCTestCase {
    private func fresh() -> (LegalAgreementService, UserDefaults) {
        let name = "legal-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return (LegalAgreementService(defaults: defaults, developmentAccepted: false), defaults)
    }

    func testAFreshInstallHasNotAccepted() {
        let (legal, _) = fresh()
        XCTAssertFalse(legal.hasAcceptedCurrent)
        XCTAssertNil(legal.acceptedAt)
    }

    func testAcceptingKeepsTheVersionAndWhen() {
        let (legal, defaults) = fresh()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        legal.accept(now: now)
        XCTAssertTrue(legal.hasAcceptedCurrent)
        XCTAssertEqual(defaults.integer(forKey: LegalAgreementService.acceptedVersionKey), LegalText.version)
        XCTAssertEqual(legal.acceptedAt, now)
        XCTAssertTrue(LegalAgreementService(defaults: defaults, developmentAccepted: false).hasAcceptedCurrent,
                      "the next launch does not ask again")
    }

    func testAnOlderVersionAsksAgain() {
        let (_, defaults) = fresh()
        defaults.set(LegalText.version - 1, forKey: LegalAgreementService.acceptedVersionKey)
        XCTAssertFalse(LegalAgreementService(defaults: defaults, developmentAccepted: false).hasAcceptedCurrent)
    }

    func testResetClearsIt() {
        let (legal, defaults) = fresh()
        legal.accept()
        legal.reset()
        XCTAssertFalse(legal.hasAcceptedCurrent)
        XCTAssertNil(defaults.object(forKey: LegalAgreementService.acceptedVersionKey))
    }

    func testOnlyADevelopmentBuildMaySkipItAndItWritesNothing() {
        let name = "legal-dev-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { UserDefaults().removePersistentDomain(forName: name) }
        XCTAssertTrue(LegalAgreementService(defaults: defaults, developmentAccepted: true).hasAcceptedCurrent)
        XCTAssertNil(defaults.object(forKey: LegalAgreementService.acceptedVersionKey), "taken as accepted, never recorded")
        XCTAssertFalse(LegalAgreementService.developmentAccepted, "not without VERBINAL_TERMS_ACCEPTED=1 (and never in the .app)")
    }
}

/// The Terms the app asks the person to accept are the published ones, word for word (publishing/terms-of-use.md is
/// the source of https://verbinal.com/verbinal-code/terms). When this fails, change both — and bump LegalText.version
/// if the change is material, so everyone is asked again.
final class LegalTextTests: XCTestCase {
    private static let markdown: String = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return (try? String(contentsOf: root.appendingPathComponent("publishing/terms-of-use.md"), encoding: .utf8)) ?? ""
    }()

    /// Words only: no markdown, no bullets, one space between words.
    static func words(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)   // [text](url)
        t = t.replacingOccurrences(of: "(?m)^\\s*(#+|-|•)\\s+", with: " ", options: .regularExpression)       // headings, bullets
        t = t.replacingOccurrences(of: "**", with: "")
        return t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func testTheAppShowsThePublishedTermsWordForWord() {
        XCTAssertFalse(Self.markdown.isEmpty, "publishing/terms-of-use.md is read from the repository")
        XCTAssertEqual(Self.words(LegalText.english.plainText), Self.words(Self.markdown))
    }

    @MainActor
    func testTheDateIsThePublishedOne() {
        XCTAssertTrue(Self.markdown.contains("**Last updated: \(LegalText.lastUpdated)**"))
        XCTAssertEqual(LegalAgreementService.currentVersion, LegalText.version)
    }
}

/// The gate itself, over a real window with the Terms not yet accepted — Verbinal's LegalAgreementGateTests contract:
/// nothing of the app beneath can be reached, I Agree waits for the agree box, the box is the person's to tick (no
/// assistant tool can), and accepting lifts the gate and brings the app — and the toolbar — back.
@MainActor
final class TermsGateTests: XCTestCase {
    private let doc = LegalText.english

    func testOnlyTheGateCanBeReachedUntilThePersonAccepts() async throws {
        try await AXReadable.require()
        let name = "legal-gate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let legal = LegalAgreementService(defaults: defaults, developmentAccepted: false)

        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 1000, height: 760),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.toolbar = AppToolbarController.shared.makeToolbar()
        window.contentView = NSHostingView(rootView: TermsGated(legal: legal) {
            VStack { Button("Beneath") {}; Text("the app") }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.uiWindowPlace(.main))
        TermsGateChrome.apply(accepted: legal.hasAcceptedCurrent, to: window)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let presenter = UIHintPresenter(store: UIHintStore(), source: AXElementSource(screenName: { _, _, _ in "gate" }),
                                        screenSignature: { "gate" })
        await presenter.ready()
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertEqual(window.toolbar?.isVisible, false, "the toolbar is outside the gate: hidden while it is up")
        let gated = presenter.snapshot().elements.filter { $0.kind.isControl }
        XCTAssertEqual(Set(gated.compactMap(\.name)), [doc.agreeToggle, doc.quitButton, doc.agreeButton],
                       "nothing of the app beneath the gate can be reached")
        let agree = try XCTUnwrap(gated.first { $0.name == doc.agreeButton })
        XCTAssertFalse(agree.enabled, "I Agree waits for the agree box")
        let box = try XCTUnwrap(gated.first { $0.name == doc.agreeToggle })
        XCTAssertFalse(box.kind.selects, "the agree box is the person's: select_ui never ticks it")
        let (_, ticked) = await presenter.select(box)
        XCTAssertFalse(ticked)
        XCTAssertFalse(legal.hasAcceptedCurrent)

        legal.accept()
        TermsGateChrome.apply(accepted: legal.hasAcceptedCurrent, to: window)
        try await Task.sleep(for: .milliseconds(500))
        let after = presenter.snapshot().elements.filter { $0.kind.isControl }.compactMap(\.name)
        XCTAssertTrue(after.contains("Beneath"), "the app is back: \(after)")
        XCTAssertFalse(after.contains(doc.agreeButton), "the gate is gone")
        XCTAssertEqual(window.toolbar?.isVisible, true)
    }
}
