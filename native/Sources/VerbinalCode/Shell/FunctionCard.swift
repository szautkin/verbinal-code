import SwiftUI

/// A compact engineering-callout card surfaced when hovering a function shape.
///
/// Styled as a dark, translucent "CAD callout" — a sibling of `ScreenCard`:
/// fixed-width, monospaced, with a hairline border and soft shadow. It is a pure
/// presentation view; the caller positions it and applies
/// `.allowsHitTesting(false)`, so nothing here intercepts mouse events.
struct FunctionCard: View {
    /// The function being described by this callout.
    let symbol: FunctionSymbol

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            titleRow
            kindRow
            Divider().overlay(Color.white.opacity(0.08))
            fileRow
            linesRow
        }
        .padding(10)
        .frame(width: 250, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(radius: 8, y: 4)
    }

    // MARK: - Rows

    /// Color swatch + function name, with an optional `async` tag.
    private var titleRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(kindColor)
                .frame(width: 8, height: 8)
            Text(symbol.name)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.tail)
            if symbol.isAsync {
                tag("async")
            }
        }
    }

    /// Uppercased kind label in the kind's hue, then `· N LOC` in secondary.
    private var kindRow: some View {
        HStack(spacing: 4) {
            Text(symbol.kind.rawValue.uppercased())
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(kindColor)
            Text("· \(symbol.loc) LOC")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    /// Bare filename (bold-ish) above its containing directory.
    private var fileRow: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(fileName)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.tail)
            Text(parentDirectory)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    /// Line range in tertiary, with an optional `exported` tag.
    private var linesRow: some View {
        HStack(spacing: 6) {
            Text("lines \(symbol.startLine)–\(symbol.endLine)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
            if symbol.isExported {
                tag("exported")
            }
        }
    }

    // MARK: - Helpers

    /// A small pill used for `async` / `exported` flags.
    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                Capsule().fill(Color.white.opacity(0.08))
            )
    }

    /// The kind's semantic hue as a SwiftUI `Color`.
    private var kindColor: Color {
        let (r, g, b) = kindColorRGB(symbol.kind)
        return Color(red: r, green: g, blue: b)
    }

    /// Last "/"-separated component of the file path (the bare filename).
    private var fileName: String {
        String(symbol.filePath.split(separator: "/").last ?? Substring(symbol.filePath))
    }

    /// The directory containing the file, or "·root" at the repository top level.
    private var parentDirectory: String {
        guard let slash = symbol.filePath.lastIndex(of: "/") else { return "·root" }
        let dir = String(symbol.filePath[..<slash])
        return dir.isEmpty ? "·root" : dir
    }
}
