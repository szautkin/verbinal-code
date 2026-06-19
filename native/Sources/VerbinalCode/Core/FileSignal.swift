import Foundation

/// How CodeWorld treats "low-signal" files — lockfiles, generated code, minified bundles, sourcemaps —
/// which are often huge by line count but meaningless in the 3D map.
enum NoiseDisplay: String, Codable, CaseIterable, Sendable {
    case shrunk   // default: their LOC is capped so a 20k-line package-lock.json doesn't dwarf real code
    case real     // true LOC-based size
    case hidden   // removed from the board entirely (still listed in the Files panel)
}

/// Classifies low-signal files and produces the "display" view of a file list used for LAYOUT only — the
/// Files panel / tree / LOC readouts always use the real sizes.
enum FileSignal {
    /// Visual LOC cap for a low-signal file — small but non-zero, so it reads as a marker, not a tower.
    static let dampedCap = 25
    /// A non-code asset/data/style file bigger than this carries no architecture worth its footprint.
    static let assetLOCThreshold = 150

    /// Name-based low-signal — noise at ANY size: lockfiles, generated/minified bundles, sourcemaps, and
    /// global / vendored stylesheets (globals.css, normalize.css, …).
    static func isLowSignal(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        if lockfiles.contains(name) || globalStyles.contains(name) { return true }
        for s in lowSignalSuffixes where name.hasSuffix(s) { return true }
        return name.contains(".generated.") || name.contains(".bundle.")
    }

    /// Low-signal for LAYOUT: name-based noise (any size) OR a LARGE non-code asset/data/style file
    /// (.css/.scss/.json/.svg/.csv/.yaml…) — big by line count but with no code architecture to show.
    /// Real code (any language, by extension) and small config/styles stay full-size.
    static func isLowSignal(path: String, loc: Int) -> Bool {
        if isLowSignal(path) { return true }
        return loc > assetLOCThreshold && assetExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Effective LOC for visual layout. `dampen == false` returns the real LOC.
    static func visualLOC(path: String, loc: Int, dampen: Bool) -> Int {
        (dampen && isLowSignal(path: path, loc: loc)) ? min(loc, dampedCap) : loc
    }

    /// `files` with every low-signal file's LOC capped (preserving path + bytes). A no-op returning the
    /// same array when `dampen` is false, so "real size" mode is byte-identical to the un-dampened layout.
    static func dampened(_ files: [FileEntry], _ dampen: Bool) -> [FileEntry] {
        guard dampen else { return files }
        return files.map { f in
            isLowSignal(path: f.path, loc: f.loc) && f.loc > dampedCap
                ? FileEntry(path: f.path, loc: dampedCap, bytes: f.bytes) : f
        }
    }

    private static let lockfiles: Set<String> = [
        "package-lock.json", "npm-shrinkwrap.json", "packages.lock.json", "yarn.lock", "pnpm-lock.yaml",
        "bun.lockb", "deno.lock", "cargo.lock", "composer.lock", "gemfile.lock", "poetry.lock",
        "pipfile.lock", "package.resolved", "go.sum", "flake.lock", "podfile.lock"]

    private static let lowSignalSuffixes: [String] = [
        ".lock", ".map", ".snap", ".min.js", ".min.mjs", ".min.css", ".pb.go", "_pb2.py", ".g.dart",
        ".freezed.dart"]

    /// Global / vendored stylesheets — boilerplate at any size.
    private static let globalStyles: Set<String> = ["globals.css", "global.css", "normalize.css", "reset.css"]

    /// Non-code asset / data / style extensions: a LARGE one (over assetLOCThreshold) is low-signal.
    private static let assetExtensions: Set<String> = [
        "css", "scss", "sass", "less", "svg", "csv", "json", "xml", "yaml", "yml", "toml"]
}
