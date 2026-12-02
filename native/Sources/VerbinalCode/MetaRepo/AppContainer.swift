import Foundation

/// The single source of truth for the app's shared on-disk base directory. Both the MCP sidecar (its
/// socket + discovery file) and the MetaRepo store (per-project metadata) resolve their base here, so the
/// App Group identifier — which must stay in lockstep with `VerbinalCode.entitlements` — is declared once.
///
/// In the signed, sandboxed App Store build the App Group container is the only directory the GUI app and
/// its `mcp` bridge subprocess (each in its own sandbox) both reach. In the unsandboxed `swift run` dev
/// build the entitlement is absent, `groupContainer()` returns nil, and callers fall back to Application
/// Support — which both unsandboxed processes resolve to the same real path. The same code is correct in
/// both worlds.
enum AppContainer {
    /// App Group shared between the GUI app and the `mcp` bridge subprocess (the SAME signed binary, so one
    /// entitlements file covers both). Team-ID-prefixed — a macOS requirement, unlike iOS's `group.` prefix.
    /// `<team>.<bundle id>`; `XcodeProjectTests` pin it to the Xcode target's DEVELOPMENT_TEAM +
    /// PRODUCT_BUNDLE_IDENTIFIER and to `VerbinalCode.entitlements`.
    static let appGroupID = "A4ABW5VD88.com.codebg.Verbinal.apps.code"

    /// The App Group container, or nil when the process isn't entitled for it (dev builds, unit tests).
    static func groupContainer() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    /// `~/Library/Application Support/VerbinalCode` — the per-user fallback base, always resolvable.
    static func supportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("VerbinalCode", isDirectory: true)
    }

    /// The base the app writes its own managed data under: the App Group container if entitled, else the
    /// Application Support fallback. (The MCP sidecar keeps its own ordered candidate list with socket-path
    /// length limits; this is the simpler "one writable base" the MetaRepo store builds its `Projects/` dir
    /// under.)
    static func managedBase() -> URL {
        writableBase   // the group container when this process may write it, else Application Support — never a
                       // path where writes silently vanish (a `swift run` binary's protected group container lost
                       // every project's layout and notes until the tool-failure convention exposed it)
    }

    /// The first base the process can really WRITE to — the App Group container, else Application Support. An
    /// unentitled process (a `swift run` binary) is handed a group path that macOS protects, so a write there fails
    /// silently; the agent session logs and kept sessions must not vanish that way. Decided once per process.
    static let writableBase: URL = {
        for base in [groupContainer(), supportDirectory()].compactMap({ $0 }) {
            let probe = base.appendingPathComponent(".write-probe-\(getpid())")
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            if (try? Data().write(to: probe)) != nil { try? FileManager.default.removeItem(at: probe); return base }
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("VerbinalCode", isDirectory: true)
    }()
}
