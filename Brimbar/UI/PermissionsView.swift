import SwiftUI

struct PermissionsView: View {
    var body: some View {
        // Re-check every second so the status flips as soon as you allow it.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Form {
                ForEach(Permission.allCases) { permission in
                    PermissionRow(permission: permission)
                }
            }
            .formStyle(.grouped)
        }
    }
}

private struct PermissionRow: View {
    let permission: Permission

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: permission.symbol)
                .font(.title2)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(permission.name)
                Text(permission.usedBy)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if permission.isGranted {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.title3)
            } else {
                Button("Allow") { permission.request() }
            }
        }
        .padding(.vertical, 4)
    }
}
