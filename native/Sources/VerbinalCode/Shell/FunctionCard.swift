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
        .cadCallout(width: 250)
    }

    // MARK: - Rows

    /// Color swatch + function name, with an optional `async` tag.
    private var titleRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(kindColor)
                .frame(width: 8, height: 8)
            Text(symbol.name)
                .font(.cadTitle)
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
                .font(.cadLabel)
                .foregroundStyle(kindColor)
            Text("· \(symbol.loc) LOC")
                .font(.cadLabel)
                .foregroundStyle(.secondary)
        }
    }

    /// Bare filename (bold-ish) above its containing directory.
    private var fileRow: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(fileName)
                .font(.cadFile)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(parentDirectory)
                .font(.cadCaption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    /// Line range in tertiary, with an optional `exported` tag.
    private var linesRow: some View {
        HStack(spacing: 6) {
            Text("lines \(symbol.startLine)–\(symbol.endLine)")
                .font(.cadCaption)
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

    private var fileName: String { symbol.filePath.pathFileName }
    private var parentDirectory: String { symbol.filePath.pathParentOrRoot }
}
