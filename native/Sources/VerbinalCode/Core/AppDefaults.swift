// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// The one settings store the app reads and writes — every singleton that keeps a preference goes through it.
///
/// It is the standard store, except in a development harness (a `swift run` binary, never the packaged app) run with
/// `VERBINAL_DEFAULTS_SUITE`: then the settings live there — a path keeps them in that folder (CFPreferences takes an
/// absolute path as a domain). A QA run that toggles a view setting no longer changes the person's app (pass 1 left
/// "Islands: Bundles Only" switched off that way).
enum AppDefaults {
    nonisolated(unsafe) static let store: UserDefaults =
        developmentSuite().flatMap { UserDefaults(suiteName: $0) } ?? .standard

    /// The harness's settings domain, or nil for the standard store.
    nonisolated static func developmentSuite(environment: [String: String] = ProcessInfo.processInfo.environment,
                                             packaged: Bool = Bundle.main.bundleURL.pathExtension == "app") -> String? {
        guard !packaged, let suite = environment["VERBINAL_DEFAULTS_SUITE"], !suite.isEmpty else { return nil }
        return suite
    }

    /// The harness's own MCP folder (socket + the file that says where it is), or nil for the shared ones. Without it a
    /// QA run's app took over the file the person's assistants read, so their bridges reached the test app — and, once
    /// it quit, nothing (QA pass 4). A `swift run` binary only, like the settings suite.
    nonisolated static func developmentMCPDirectory(environment: [String: String] = ProcessInfo.processInfo.environment,
                                                    packaged: Bool = Bundle.main.bundleURL.pathExtension == "app") -> URL? {
        guard !packaged, let dir = environment["VERBINAL_MCP_DIR"], !dir.isEmpty else { return nil }
        return URL(fileURLWithPath: dir, isDirectory: true)
    }
}
