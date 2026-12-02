import AppKit
import Foundation

/// Another copy of Verbinal Code running here — a development `swift run` beside the installed app, or two installed
/// ones. Both advertise their server where a bridge looks, so an assistant may reach the other one. Verbinal's
/// OtherVerbinals (canfar-mac MCP/OtherVerbinals.swift), for this app: by bundle id, and by executable name, since a
/// development binary has no bundle id. Bridges (`… mcp`) are not apps macOS lists. Plan I2.
struct OtherCopy: Encodable, Sendable, Equatable {
    let pid: Int32
    /// When it started, ISO 8601 — nil when macOS does not say (a process launched from a terminal or Xcode).
    let since: String?
    /// What it runs from.
    let path: String
}

enum OtherCopies {
    static let bundleID = "com.codebg.Verbinal.apps.code"
    static let executableNames: Set<String> = ["Verbinal Code", "VerbinalCode"]

    /// A running app, as macOS lists it.
    struct Running {
        let pid: pid_t
        let launched: Date?
        let path: String?
        let bundleID: String?
        let executable: String?
        /// An app with windows, not a helper.
        let regular: Bool
    }

    /// The other copies running now, oldest first; nil when there is none.
    @MainActor static func now() -> [OtherCopy]? {
        let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.map {
            Running(pid: $0.processIdentifier, launched: $0.launchDate, path: ($0.bundleURL ?? $0.executableURL)?.path,
                    bundleID: $0.bundleIdentifier, executable: $0.executableURL?.lastPathComponent,
                    regular: $0.activationPolicy == .regular)
        }
        return others(running, me: ProcessInfo.processInfo.processIdentifier)
    }

    static func others(_ running: [Running], me: pid_t) -> [OtherCopy]? {
        let mine = running.filter { r in
            r.pid != me && r.regular && (r.bundleID == bundleID || r.executable.map(executableNames.contains) == true)
        }
        let others = mine.sorted { ($0.launched ?? .distantPast) < ($1.launched ?? .distantPast) }
            .map { OtherCopy(pid: $0.pid, since: $0.launched?.ISO8601Format(), path: $0.path ?? "") }
        return others.isEmpty ? nil : others
    }

    /// In words, for Settings and Diagnostics.
    static func warning(_ others: [OtherCopy]) -> String {
        let first = others[0]
        let since = first.since.flatMap { try? Date($0, strategy: .iso8601) }.map { ", since " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
        let more = others.count > 1 ? " (and \(others.count - 1) more)" : ""
        return "Another Verbinal Code is running\(more)\(since) — \(first.path): an assistant may reach it instead of this one. Quit it (⌘Q in its window), then reconnect the assistant."
    }
}
