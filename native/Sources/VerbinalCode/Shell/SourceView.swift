import SwiftUI
import AppKit

// "Code" tab: a read-only source view of the currently selected file. Reads from disk
// (repo.root/selectedPath) whenever the selection changes; directories show a placeholder.
struct SourceView: View {
    @ObservedObject var model: AppModel
    @State private var content = ""
    @State private var loadedPath: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if currentFilePath != nil {
                CodeTextView(text: content)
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

// Read-only, monospaced, non-wrapping NSTextView wrapped for SwiftUI — handles large
// files and horizontal scroll far better than a SwiftUI Text in a ScrollView.
struct CodeTextView: NSViewRepresentable {
    let text: String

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
        guard let tv = scroll.documentView as? NSTextView, tv.string != text else { return }
        tv.string = text
        tv.scrollRangeToVisible(NSRange(location: 0, length: 0))   // back to top on a new file
    }
}
