import Foundation

/// How a tool says it could NOT do what was asked — so the assistant, and the session log, see a failure instead of an
/// answer that reads like success ("no such note", "unknown tab", "write failed" used to come back with isError false).
///
/// The rule (dev_info/verbinal-tools-parity-plan.md, J1): a call that could not do what it was asked — an unknown id or
/// value, a missing argument, an unmet precondition (no repository open), a refusal, a failed write — FAILS. An honest
/// empty answer ("no callers of x", "no diagnostics in the open file") is still an answer.
///
/// Tools return text; a failure is that text marked by `fail(_:)`. `MCPServer.handle` is the one place that reads the
/// mark: it strips it and answers `isError: true`. (A Result type through all 144 closures would say the same thing with
/// far more churn; the mark keeps every tool's signature and keeps the decision in one place.)
enum ToolOutcome {
    /// Never in a tool's own words: two control characters around a word.
    static let failureMark = "\u{1}fail\u{1}"

    static func fail(_ message: String) -> String { failureMark + message }

    static func isFailure(_ text: String) -> Bool { text.hasPrefix(failureMark) }

    /// The words the assistant reads, without the mark.
    static func message(_ text: String) -> String {
        isFailure(text) ? String(text.dropFirst(failureMark.count)) : text
    }

    /// The model's own refactor results say how they failed in their first words; at the tool boundary those become
    /// failures (the model's methods also serve the UI, which shows the same words).
    static let modelFailurePrefixes = ["move failed", "extract failed", "rename failed", "rename would fail", "no repo open"]

    static func classify(_ text: String) -> String {
        modelFailurePrefixes.contains { text.hasPrefix($0) } ? fail(text) : text
    }
}

extension AppActions {
    /// This call could not do what was asked: the assistant gets `isError: true` and these words.
    func fail(_ message: String) -> String { ToolOutcome.fail(message) }
}
