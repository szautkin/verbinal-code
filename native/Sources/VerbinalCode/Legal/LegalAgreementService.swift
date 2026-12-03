// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// Whether the person has accepted the current Terms of Use — Verbinal's LegalAgreementService (canfar-mac), with its
/// keys. Acceptance is versioned: bump `LegalText.version` when the Terms change materially and everyone is asked again
/// on the next launch. The accepted version and when are kept in the app's settings.
@MainActor
final class LegalAgreementService: ObservableObject {
    static let shared = LegalAgreementService()

    /// Keep in lockstep with `LegalText.version`.
    static let currentVersion = LegalText.version
    static let acceptedVersionKey = "legal.acceptedTermsVersion"
    static let acceptedAtKey = "legal.acceptedTermsAt"

    private let defaults: UserDefaults
    private let developmentAccepted: Bool
    @Published private(set) var acceptedVersion: Int

    init(defaults: UserDefaults = AppDefaults.store, developmentAccepted: Bool = LegalAgreementService.developmentAccepted) {
        self.defaults = defaults
        self.developmentAccepted = developmentAccepted
        acceptedVersion = defaults.integer(forKey: Self.acceptedVersionKey)
    }

    /// A development harness (`swift run` binary, never the packaged app) may launch with the Terms taken as accepted —
    /// `VERBINAL_TERMS_ACCEPTED=1`, as the QA harnesses do. Nothing is written; the packaged app always asks.
    nonisolated static var developmentAccepted: Bool {
        Bundle.main.bundleURL.pathExtension != "app" && ProcessInfo.processInfo.environment["VERBINAL_TERMS_ACCEPTED"] == "1"
    }

    /// True once the person has accepted a version at least as new as the current Terms.
    var hasAcceptedCurrent: Bool { developmentAccepted || acceptedVersion >= Self.currentVersion }

    /// When the current Terms were accepted (nil if never, or an older version).
    var acceptedAt: Date? {
        guard acceptedVersion >= Self.currentVersion else { return nil }
        let t = defaults.double(forKey: Self.acceptedAtKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    /// Records acceptance of the current Terms.
    func accept(now: Date = Date()) {
        acceptedVersion = Self.currentVersion
        defaults.set(Self.currentVersion, forKey: Self.acceptedVersionKey)
        defaults.set(now.timeIntervalSince1970, forKey: Self.acceptedAtKey)
    }

    /// Clears acceptance (tests).
    func reset() {
        acceptedVersion = 0
        defaults.removeObject(forKey: Self.acceptedVersionKey)
        defaults.removeObject(forKey: Self.acceptedAtKey)
    }
}
