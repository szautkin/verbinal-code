// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
@testable import VerbinalCode

/// QA3-04: a walk-through's words — `code` as code, links never live — and a bar as wide as its title needs.
final class FlowTextTests: XCTestCase {
    func testBackticksBecomeCodeWithoutTheMarks() {
        let a = FlowText.styled("Run `VerbinalCode mcp` to connect")
        XCTAssertEqual(String(a.characters), "Run VerbinalCode mcp to connect")
        let code = a.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }
        XCTAssertEqual(code.map { String(a[$0.range].characters) }, ["VerbinalCode mcp"])
    }

    func testALinkInAFlowIsTextNotALink() {
        // A flow is a file from someone's repository: its caption can't send the person to a page.
        let a = FlowText.styled("See [the docs](https://example.com/x) and <https://example.com/y>")
        XCTAssertTrue(a.runs.allSatisfy { $0.link == nil })
        XCTAssertEqual(String(a.characters), "See the docs and https://example.com/y")
    }

    func testPlainTextStaysAsWritten() {
        XCTAssertEqual(FlowText.plain("Domain on ground (y=0), App in middle"), "Domain on ground (y=0), App in middle")
        XCTAssertEqual(FlowText.plain("a `b` c"), "a b c")
    }

    func testTheBarGrowsToItsTitleUpToTheRoomItHas() {
        let long = "Verbinal Code — Clean Architecture (3 Tiers, rebuilt from QA pass 3)"   // the capture's, cut at "3 Tie..."
        let titleW = CodeFlowPlayer.textWidth(long, CodeFlowPlayer.titleFont)
        // A 1,020-pt board leaves the bar 748 pt (the minimap on the left, a margin on the right).
        let fit = CodeFlowPlayer.layout(title: long, stepTitle: "1. Clean Architecture — 3 Elevation Tiers", lens: true, available: 748)
        XCTAssertGreaterThan(fit.width, CodeFlowPlayer.minWidth, "wider than the old 600 cap")
        XCTAssertLessThanOrEqual(fit.width, 748)
        // What the header holds besides the title, in the compact form: padding, the icon, the buttons.
        let compactRest = fit.width - titleW
        XCTAssertGreaterThan(compactRest, 0)
        XCTAssertTrue(fit.compactLabel || fit.width >= titleW + 300, "the title fits: the label shortened first if needed")
    }

    func testAShortTitleKeepsTheUsualBarAndTheFullLabel() {
        let fit = CodeFlowPlayer.layout(title: "MVC", stepTitle: "1. Model", lens: true, available: 1200)
        XCTAssertEqual(fit, .init(width: CodeFlowPlayer.minWidth, compactLabel: false))
    }

    func testNoRoomShortensTheLabelAndNeverOverflows() {
        let fit = CodeFlowPlayer.layout(title: String(repeating: "Long title ", count: 20), stepTitle: nil, lens: true, available: 500)
        XCTAssertEqual(fit.width, 500)
        XCTAssertTrue(fit.compactLabel)
    }
}
