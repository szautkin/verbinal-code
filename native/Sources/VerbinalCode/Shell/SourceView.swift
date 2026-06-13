import SwiftUI
import AppKit

// "Code" tab: a read-only source view of the currently selected file. Reads from disk
// whenever the selection changes. When a function is selected, the view scrolls to it and
// spotlights its line range while the rest of the file is shaded — "open file, find the function."
struct SourceView: View {
    @ObservedObject var model: AppModel
    @State private var content = ""
    @State private var loadedPath: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if currentFilePath != nil {
                CodeTextView(text: content, highlight: highlightLines)
            } else {
                placeholder
            }
        }
        .task(id: model.selectedPath) { await load() }
    }

    private var currentFilePath: String? {
        guard let sel = model.selectedPath, let repo = model.repo,
              repo.files.contains(where: { $0.path == sel }) else { return nil }
        return sel
    }

    // Line range (1-based, inclusive) to spotlight — only when the selected function lives
    // in the file currently shown.
    private var highlightLines: ClosedRange<Int>? {
        guard let fn = model.selectedFunction, fn.filePath == currentFilePath else { return nil }
        return fn.startLine...max(fn.startLine, fn.endLine)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.plaintext")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(currentFilePath ?? "No file selected")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(currentFilePath == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if let fn = model.selectedFunction, fn.filePath == currentFilePath {
                Text("\(fn.name)  ·  L\(fn.startLine)–\(fn.endLine)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var placeholder: some View {
        VStack {
            Spacer()
            Text("Select a file to view its source")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load() async {
        guard let path = currentFilePath, let repo = model.repo else {
            content = ""
            loadedPath = nil
            return
        }
        if loadedPath == path { return }
        let full = repo.root + "/" + path
        content = await Task.detached(priority: .userInitiated) { () -> String in
            guard let data = FileManager.default.contents(atPath: full) else { return "(unable to read file)" }
            if data.count > 3_000_000 { return "(file too large to display — \(data.count) bytes)" }
            return String(data: data, encoding: .utf8) ?? "(binary or non-UTF-8 file)"
        }.value
        loadedPath = path
    }
}

// Read-only, monospaced, non-wrapping NSTextView wrapped for SwiftUI. Optionally spotlights
// a line range: shades the rest of the file, brightens + background-highlights the range,
// and scrolls it to the centre.
struct CodeTextView: NSViewRepresentable {
    let text: String
    var highlight: ClosedRange<Int>? = nil

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        if let tv = scroll.documentView as? NSTextView {
            tv.isEditable = false
            tv.isSelectable = true
            tv.isRichText = false
            tv.isAutomaticQuoteSubstitutionEnabled = false
            tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            tv.textContainerInset = NSSize(width: 8, height: 8)
            tv.isHorizontallyResizable = true
            tv.textContainer?.widthTracksTextView = false
            tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude)
            tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            tv.string = text
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        let textChanged = tv.string != text
        if textChanged {
            tv.string = text
            tv.scrollRangeToVisible(NSRange(location: 0, length: 0))
        }
        applySpotlight(tv, scroll: scroll)
    }

    private func applySpotlight(_ tv: NSTextView, scroll: NSScrollView) {
        guard let ts = tv.textStorage else { return }
        let full = NSRange(location: 0, length: ts.length)
        ts.beginEditing()
        ts.removeAttribute(.backgroundColor, range: full)
        if let lines = highlight, let r = charRange(forLines: lines, in: tv.string) {
            ts.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: full)   // shade
            ts.addAttribute(.foregroundColor, value: NSColor.textColor, range: r)               // spotlight
            ts.addAttribute(.backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.22), range: r)
            ts.endEditing()
            DispatchQueue.main.async { center(range: r, tv: tv, scroll: scroll) }
        } else {
            ts.addAttribute(.foregroundColor, value: NSColor.textColor, range: full)            // un-shade
            ts.endEditing()
        }
    }

    private func charRange(forLines lines: ClosedRange<Int>, in s: String) -> NSRange? {
        let ns = s as NSString
        var ranges: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length),
                               options: [.byLines, .substringNotRequired]) { _, _, enclosing, _ in
            ranges.append(enclosing)
        }
        guard !ranges.isEmpty else { return nil }
        let lo = min(max(1, lines.lowerBound), ranges.count)
        let hi = min(max(lo, lines.upperBound), ranges.count)
        let start = ranges[lo - 1].location
        let end = ranges[hi - 1].location + ranges[hi - 1].length
        return NSRange(location: start, length: max(0, end - start))
    }

    private func center(range r: NSRange, tv: NSTextView, scroll: NSScrollView) {
        guard let lm = tv.layoutManager, let tc = tv.textContainer else {
            tv.scrollRangeToVisible(r); return
        }
        let glyphRange = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
        var rect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
        rect.origin.y += tv.textContainerInset.height
        let clip = scroll.contentView
        let targetY = max(0, rect.midY - clip.bounds.height / 2)
        clip.scroll(to: NSPoint(x: 0, y: targetY))
        scroll.reflectScrolledClipView(clip)
    }
}
