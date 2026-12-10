import SwiftUI

/// A compact engineering-callout card surfaced when hovering a file prism.
///
/// Styled as a dark, translucent "CAD callout": fixed-width, monospaced, with a
/// hairline border and soft shadow. It is a pure presentation view — the caller
/// is responsible for positioning and for applying `.allowsHitTesting(false)`,
/// so nothing here intercepts mouse events.
struct ScreenCard: View {
    /// Repo-relative, "/"-separated path of the hovered file.
    let path: String
    /// The repo this file belongs to; used to resolve metadata and the git root.
    let repo: RepoModel
    /// When supplied, the card shows the graffiti "Spray" section (editable when the card
    /// is hit-testable, i.e. the pinned selected-file card; read-only in the hover card).
    var model: AppModel? = nil

    /// Last commit that touched `path`, loaded asynchronously on appearance.
    /// `nil` while loading (or if git found nothing) — see `body` for handling.
    @State private var commit: CommitInfo?

    var body: some View {
        // Looked up lazily; may be nil if the path isn't in the model (e.g. the
        // file was removed). The card still renders, just without size/LOC info.
        let file = model?.fileEntry(path) ?? (model == nil ? repo.files.first { $0.path == path } : nil)   // O(1) with a model

        VStack(alignment: .leading, spacing: 6) {
            header
            if let file {
                metadataRow(for: file)
            }
            if let model, let change = model.gitWorking.files[path] {   // the git glow, in words
                Label(change.title, systemImage: "circle.fill").font(.cadCaption).foregroundStyle(model.gitGlow.swatch(change))
            }
            Divider().overlay(Color.cardHairline)
            commitSection
            if let model {
                MarkSection(model: model, path: path)
                SpraySection(model: model, path: path)
            }
        }
        .cadCallout(width: 260)
        // Re-fetch whenever the hovered path changes; keyed so switching prisms
        // cancels the previous lookup and starts a fresh one.
        .task(id: path) {
            commit = await GitMeta.shared.lastCommit(root: repo.root, path: path)
        }
    }

    // MARK: - Sections

    /// Filename headline plus its parent directory beneath, both monospaced.
    private var header: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(fileName)
                .font(.cadTitle)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(parentDirectory)
                .font(.cadCaption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    /// One compact line: language · LOC · human-readable byte size.
    private func metadataRow(for file: FileEntry) -> some View {
        Text("\(language(for: fileName)) · \(file.loc) LOC · \(humanBytes(file.bytes))")
            .font(.cadBody)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    /// Last-commit detail, or a placeholder while the lookup is in flight.
    @ViewBuilder
    private var commitSection: some View {
        if let c = commit {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(c.shortSHA) · \(c.author) · \(c.date)")
                    .font(.cadCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(c.subject)
                    .font(.cadBody)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
        } else {
            Text("loading commit…")
                .font(.cadCaption)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Path helpers

    private var fileName: String { path.pathFileName }
    private var parentDirectory: String { path.pathParentOrRoot }

    // MARK: - Formatting helpers

    /// Map a filename's extension to a human language label. Falls back to the
    /// uppercased extension, or "—" when there is no extension at all.
    private func language(for name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "—" }
        let ext = name[name.index(after: dot)...].lowercased()
        switch ext {
        case "swift":          return "Swift"
        case "ts":             return "TypeScript"
        case "tsx":            return "TSX"
        case "js":             return "JavaScript"
        case "jsx":            return "JSX"
        case "md":             return "Markdown"
        case "json":           return "JSON"
        case "py":             return "Python"
        case "rs":             return "Rust"
        case "go":             return "Go"
        case "c":              return "C"
        case "h":              return "Header"
        case "cpp", "cc":      return "C++"
        case "css":            return "CSS"
        case "html":           return "HTML"
        case "yml", "yaml":    return "YAML"
        case "sh":             return "Shell"
        case "txt":            return "Text"
        default:               return ext.isEmpty ? "—" : ext.uppercased()
        }
    }

    /// Render a byte count as B / KB / MB. Bytes are shown whole; KB and MB get
    /// one decimal place. Thresholds use 1024 so they line up with on-disk sizes.
    private func humanBytes(_ bytes: Int) -> String {
        let b = Double(bytes)
        if bytes < 1024 {
            return "\(bytes) B"
        } else if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", b / 1024)
        } else {
            return String(format: "%.1f MB", b / (1024 * 1024))
        }
    }
}
