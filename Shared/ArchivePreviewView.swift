import SwiftUI

/// Read-only view of what's inside an archive. Used by the Quick Look preview.
struct ArchivePreviewView: View {
    let name: String
    let tree: ArchiveTree

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "archivebox.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.headline)
                        .lineLimit(1)
                    Text("\(tree.fileCount) files · \(tree.totalSize.formatted(.byteCount(style: .file)))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if tree.hasEncrypted {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)

            Divider()

            List {
                ForEach(tree.items(in: "")) { node in
                    PreviewRow(node: node, tree: tree)
                }
            }
            .listStyle(.inset)
        }
    }
}

private struct PreviewRow: View {
    let node: ArchiveNode
    let tree: ArchiveTree

    var body: some View {
        if node.isDirectory {
            DisclosureGroup {
                ForEach(tree.items(in: node.path)) { child in
                    PreviewRow(node: child, tree: tree)
                }
            } label: {
                label
            }
        } else {
            label
        }
    }

    private var label: some View {
        HStack {
            Image(systemName: node.isDirectory ? "folder.fill" : "doc")
                .foregroundStyle(node.isDirectory ? Color.accentColor : .secondary)
                .frame(width: 18)
            Text(node.name)
                .lineLimit(1)
            Spacer()
            Text(node.size.formatted(.byteCount(style: .file)))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}
