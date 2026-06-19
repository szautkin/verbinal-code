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

    /// Lockfiles + generated/minified/sourcemap artifacts: huge line counts, no architectural meaning.
    static func isLowSignal(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        if lockfiles.contains(name) { return true }
        for s in lowSignalSuffixes where name.hasSuffix(s) { return true }
        return name.contains(".generated.") || name.contains(".bundle.")
    }

    /// Effective LOC for visual layout. `dampen == false` returns the real LOC.
    static func visualLOC(path: String, loc: Int, dampen: Bool) -> Int {
        (dampen && isLowSignal(path)) ? min(loc, dampedCap) : loc
    }

    /// `files` with every low-signal file's LOC capped (preserving path + bytes). A no-op returning the
    /// same array when `dampen` is false, so "real size" mode is byte-identical to the un-dampened layout.
    static func dampened(_ files: [FileEntry], _ dampen: Bool) -> [FileEntry] {
        guard dampen else { return files }
        return files.map { f in
            isLowSignal(f.path) && f.loc > dampedCap ? FileEntry(path: f.path, loc: dampedCap, bytes: f.bytes) : f
        }
    }

    private static let lockfiles: Set<String> = [
        "package-lock.json", "npm-shrinkwrap.json", "packages.lock.json", "yarn.lock", "pnpm-lock.yaml",
        "bun.lockb", "deno.lock", "cargo.lock", "composer.lock", "gemfile.lock", "poetry.lock",
        "pipfile.lock", "package.resolved", "go.sum", "flake.lock", "podfile.lock"]

    private static let lowSignalSuffixes: [String] = [
        ".lock", ".map", ".snap", ".min.js", ".min.mjs", ".min.css", ".pb.go", "_pb2.py", ".g.dart",
        ".freezed.dart"]
}
