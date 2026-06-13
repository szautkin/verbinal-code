import Foundation

// A hierarchical node for the SwiftUI outline (OutlineGroup).
// `id` is the full repo-relative path. `children` is nil for files so the
// outline treats them as leaves, and non-nil (possibly empty) for directories.
struct FileTreeNode: Identifiable {
    let id: String
    let name: String
    let isDir: Bool
    let loc: Int
    var children: [FileTreeNode]?
}

enum FileTree {
    // Mutable accumulator used while building the tree. Structs can't easily
    // nest-mutate, so we accumulate in a reference type and snapshot at the end.
    private final class Builder {
        let path: String          // full repo-relative path ("" for the synthetic root)
        let name: String
        var loc: Int = 0          // own loc for files; descendant sum for dirs
        let isDir: Bool
        var childDirs: [String: Builder] = [:]
        var childFiles: [Builder] = []

        init(path: String, name: String, isDir: Bool) {
            self.path = path
            self.name = name
            self.isDir = isDir
        }

        // Snapshot into immutable nodes, directories first then files,
        // each group sorted alphabetically by name.
        func snapshot() -> FileTreeNode {
            if isDir {
                let dirs = childDirs.values
                    .sorted { $0.name < $1.name }
                    .map { $0.snapshot() }
                let files = childFiles
                    .sorted { $0.name < $1.name }
                    .map { $0.snapshot() }
                return FileTreeNode(id: path, name: name, isDir: true, loc: loc, children: dirs + files)
            } else {
                return FileTreeNode(id: path, name: name, isDir: false, loc: loc, children: nil)
            }
        }
    }

    static func build(from files: [FileEntry]) -> [FileTreeNode] {
        let root = Builder(path: "", name: "", isDir: true)

        for file in files {
            let components = file.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard !components.isEmpty else { continue }

            var node = root
            // Walk/create directory ancestors and add this file's loc to each.
            node.loc += file.loc
            for i in 0..<(components.count - 1) {
                let name = components[i]
                let childPath = components[0...i].joined(separator: "/")
                let dir: Builder
                if let existing = node.childDirs[name] {
                    dir = existing
                } else {
                    dir = Builder(path: childPath, name: name, isDir: true)
                    node.childDirs[name] = dir
                }
                dir.loc += file.loc
                node = dir
            }

            // Leaf file node.
            let leaf = Builder(path: file.path, name: components[components.count - 1], isDir: false)
            leaf.loc = file.loc
            node.childFiles.append(leaf)
        }

        // Emit the root's children directly (no synthetic root node).
        return root.snapshot().children ?? []
    }
}
