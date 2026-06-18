import SwiftUI

/// The CodeWorld **History** tab: the repo's commit timeline. Selecting a commit shows its hash, message,
/// and the files it touched — and outlines those files (amber) in the 3D scene. "View repo at this commit"
/// reconstructs the board as it was then (spinner); "Return to live" comes back to the working tree.
struct HistoryPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.isTimeTravelling, let c = model.viewingCommit {
                HStack(spacing: 8) {
                    Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange)
                    Text("Viewing \(c.shortSHA)").font(.system(size: 11, weight: .semibold, design: .monospaced))
                    Spacer()
                    Button("Return to live") { model.returnToLive() }.controlSize(.small)
                }
                .padding(8)
                .background(Color.orange.opacity(0.16))
                Divider()
            }

            if model.commits.isEmpty {
                VStack { Spacer(); Text("No git history").font(.system(size: 12)).foregroundStyle(.secondary); Spacer() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.commits) { commitRow($0) }
                    }
                }
                if let c = model.selectedCommit { Divider(); detail(c) }
            }
        }
    }

    private func commitRow(_ c: Commit) -> some View {
        let selected = model.selectedCommit?.id == c.id
        return Button { model.selectCommit(c) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(c.subject).font(.system(size: 12)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(c.shortSHA).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    Text(c.date).font(.system(size: 10)).foregroundStyle(.secondary)
                    Text(c.author).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func detail(_ c: Commit) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(c.shortSHA).font(.system(size: 11, weight: .semibold, design: .monospaced))
                Spacer()
                Button("View repo @ commit") { model.viewRepoAtCommit(c) }.controlSize(.small)
            }
            Text(c.subject).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            Text("\(model.commitAffectedFiles.count) file(s) changed · \(model.highlightedFiles.count) on the map")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(model.commitAffectedFiles, id: \.self) { p in
                        Button { model.selectPicked(.file(p), additive: false) } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(model.highlightedFiles.contains(p) ? Color.orange : Color.secondary.opacity(0.35))
                                    .frame(width: 5, height: 5)
                                Text(p).font(.system(size: 10, design: .monospaced))
                                    .lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(model.highlightedFiles.contains(p) ? .primary : .secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 170)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
