import Carbon.HIToolbox
import SwiftUI

/// Click, then press a key combo. Esc cancels, Delete clears.
struct ShortcutRecorder: View {
    let shortcut: Shortcut?
    let onChange: (Shortcut?) -> Void

    @State private var isRecording = false
    @State private var isHovering = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            // Clear button shows on hover, so the list stays calm.
            Button {
                onChange(nil)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .opacity(shortcut != nil && isHovering && !isRecording ? 1 : 0)
            .help("Remove shortcut")

            Button(action: toggleRecording) {
                Group {
                    if isRecording {
                        Text("Press keys…")
                            .foregroundStyle(Color.accentColor)
                    } else if let shortcut {
                        KeyCaps(text: shortcut.display)
                    } else {
                        Text("Record")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .frame(minWidth: 96, minHeight: 26)
                .padding(.horizontal, 4)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isRecording ? Color.accentColor.opacity(0.12) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(isRecording ? Color.accentColor : Color.secondary.opacity(0.25),
                                      lineWidth: isRecording ? 1.5 : 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .onHover { isHovering = $0 }
        .onDisappear(perform: stop)
    }

    private func toggleRecording() {
        isRecording ? stop() : start()
    }

    private func start() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch Int(event.keyCode) {
            case kVK_Escape:
                stop()
            case kVK_Delete, kVK_ForwardDelete:
                onChange(nil)
                stop()
            default:
                guard let new = Shortcut(event: event) else { NSSound.beep(); return nil }
                onChange(new)
                stop()
            }
            return nil
        }
    }

    private func stop() {
        isRecording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// Shows "⌃⌥←" as three separate keys.
struct KeyCaps: View {
    let text: String

    private var keys: [String] {
        var keys: [String] = []
        var rest = ""
        for char in text {
            if "⌃⌥⇧⌘".contains(char) { keys.append(String(char)) } else { rest.append(char) }
        }
        if !rest.isEmpty { keys.append(rest) }
        return keys
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .frame(minWidth: 20, minHeight: 20)
                    .padding(.horizontal, key.count > 1 ? 5 : 0)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(.background.secondary)
                            .shadow(color: .black.opacity(0.25), radius: 0, y: 1)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(.secondary.opacity(0.3), lineWidth: 0.5)
                    )
            }
        }
    }
}
