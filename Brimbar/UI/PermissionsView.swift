import SwiftUI

struct PermissionsView: View {
    var body: some View {
        // Re-check every second so the status flips as soon as you allow it.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Form {
                Section {
                    ForEach(Permission.allCases) { permission in
                        PermissionRow(permission: permission)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
}

extension Permission {
    var tint: Color {
        switch self {
        case .accessibility: .blue
        case .screenRecording: .red
        case .finderAutomation: .cyan
        }
    }
}

private struct PermissionRow: View {
    let permission: Permission

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: permission.symbol, tint: permission.tint, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(permission.name)
                    .font(.body.weight(.medium))
                Text(permission.usedBy)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if permission.isGranted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.green)
            } else {
                Button("Allow") { permission.request() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
            }
        }
        .padding(.vertical, 6)
    }
}
