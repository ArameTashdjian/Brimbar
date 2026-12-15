import Foundation

nonisolated struct ArchiveNode: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let name: String
    let isDirectory: Bool
    var size: Int64
    var modified: Date?
    var isEncrypted: Bool
    var itemCount: Int
}

/// Turns the flat entry list into folders, including folders the archive only implies.
nonisolated struct ArchiveTree: Sendable {
    private let children: [String: [ArchiveNode]]
    let fileCount: Int
    let totalSize: Int64
    let hasEncrypted: Bool

    init(entries: [ArchiveEntry]) {
        var nodes: [String: ArchiveNode] = [:]

        func addFolder(_ path: String) {
            guard !path.isEmpty, nodes[path] == nil else { return }
            nodes[path] = ArchiveNode(
                path: path, name: (path as NSString).lastPathComponent, isDirectory: true,
                size: 0, modified: nil, isEncrypted: false, itemCount: 0
            )
            addFolder(Self.parent(of: path))
        }

        for entry in entries {
            if entry.isDirectory {
                addFolder(entry.path)
                nodes[entry.path]?.modified = entry.modified
            } else {
                nodes[entry.path] = ArchiveNode(
                    path: entry.path, name: (entry.path as NSString).lastPathComponent, isDirectory: false,
                    size: entry.size, modified: entry.modified, isEncrypted: entry.isEncrypted, itemCount: 0
                )
                addFolder(Self.parent(of: entry.path))
            }
        }

        // Folder sizes add up everything inside.
        for node in nodes.values where !node.isDirectory {
            var folder = Self.parent(of: node.path)
            while !folder.isEmpty {
                nodes[folder]?.size += node.size
                folder = Self.parent(of: folder)
            }
        }

        var grouped = Dictionary(grouping: nodes.values) { Self.parent(of: $0.path) }
        for (folder, items) in grouped {
            nodes[folder]?.itemCount = items.count
            grouped[folder] = items.sorted(by: Self.order)
        }
        // Counts changed after grouping; refresh folder nodes inside each group.
        for (folder, items) in grouped {
            grouped[folder] = items.map { nodes[$0.path] ?? $0 }
        }

        children = grouped
        let files = nodes.values.filter { !$0.isDirectory }
        fileCount = files.count
        totalSize = files.reduce(0) { $0 + $1.size }
        hasEncrypted = files.contains(where: \.isEncrypted)
    }

    func items(in folder: String) -> [ArchiveNode] {
        children[folder] ?? []
    }

    /// Files and folders anywhere whose name contains `query`.
    func search(_ query: String) -> [ArchiveNode] {
        children.values.joined()
            .filter { $0.name.localizedCaseInsensitiveContains(query) }
            .sorted(by: Self.order)
    }

    static func parent(of path: String) -> String {
        (path as NSString).deletingLastPathComponent
    }

    /// Folders first, then names in Finder order.
    private static func order(_ a: ArchiveNode, _ b: ArchiveNode) -> Bool {
        if a.isDirectory != b.isDirectory { return a.isDirectory }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}
