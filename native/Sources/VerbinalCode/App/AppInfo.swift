import Foundation

/// The app's identity + legal notices — ONE source for the About panel, the Help sheet's footer,
/// and anywhere else that names the app. (A bare SPM binary has no bundle Info.plist to read these
/// from; the signed .app's plist should be kept in sync with `version`.)
enum AppInfo {
    static let name = "Verbinal Code"
    static let version = "0.1.0"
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
