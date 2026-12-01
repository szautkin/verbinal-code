import Foundation

/// The app's identity + legal notices — ONE source for the About panel, the Help sheet's footer,
/// and anywhere else that names the app.
enum AppInfo {
    static let name = "Verbinal Code"
    /// The marketing version — its ONE home: bump it here per release. `make-app.sh` reads this line and stamps
    /// it into the packaged Info.plist (CFBundleShortVersionString) beside the AUTOMATIC build number (the git
    /// commit count) and the commit itself. `AppInfoTests` pins the line's shape the script's pattern expects.
    static let marketingVersion = "0.0.1"

    /// What THIS running copy is. The packaged app reads its own Info.plist — exactly what was stamped and
    /// shipped; a bare SwiftPM/Xcode run has no bundle plist, so it reports `marketingVersion`, build "dev".
    struct Version: Equatable {
        let marketing: String, build: String, commit: String?
        var display: String { "\(marketing) (\(build))" }
    }
    static func version(info: [String: Any]?) -> Version {
        Version(marketing: info?["CFBundleShortVersionString"] as? String ?? marketingVersion,
                build: info?["CFBundleVersion"] as? String ?? "dev",
                commit: info?["VerbinalGitCommit"] as? String)
    }
    static let current = version(info: Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.infoDictionary : nil)
    static let copyright = "© 2026 Serhii Zautkin"
    static let licenseLine = "Open source under the Mozilla Public License 2.0 — see the LICENSE file."
    /// MPL-2.0 §6–7 in one breath: the AS-IS disclaimer + no-liability terms surfaced to the user.
    static let asIsNotice = """
        Provided “AS IS”, without warranty of any kind, expressed or implied. In no event shall the \
        authors be liable for any claim, damages or other liability arising from the use of this \
        software (MPL-2.0 §6–7). No telemetry; no network connections; your repositories stay yours.
        """
    /// Third-party attribution (Apache-2.0 §4d NOTICE reproduction). Full text: THIRD-PARTY.md.
    static let acknowledgements = "Includes swift-syntax © Apple Inc. and the Swift project authors, "
        + "licensed under Apache-2.0 with the Runtime Library Exception (see THIRD-PARTY.md)."
}
