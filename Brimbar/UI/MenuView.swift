import SwiftUI

struct MenuView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 2) {
                ForEach(Feature.allCases) { feature in
                    FeatureRow(feature: feature)
                }
            }
            .padding(8)

            Divider()

            HStack {
                Button {
                    SettingsWindow.shared.show()
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                Spacer()
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Label("Quit", systemImage: "power")
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: 280)
    }
}

private struct FeatureRow: View {
    @Environment(AppState.self) private var state
    let feature: Feature

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if feature.isBuilt && state.features.isOn(feature) {
                FeatureDetail(feature: feature)
                    .padding(.leading, 30)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: feature.symbol)
                .frame(width: 20)
                .foregroundStyle(feature.isBuilt ? .primary : .tertiary)
            Text(feature.name)
                .foregroundStyle(feature.isBuilt ? .primary : .secondary)
            Spacer()
            if feature.isBuilt {
                Toggle("", isOn: state.features.binding(feature))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
            } else {
                Text("Soon")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

/// Extra controls shown under a feature while it's on.
private struct FeatureDetail: View {
    @Environment(AppState.self) private var state
    let feature: Feature

    var body: some View {
        switch feature {
        case .clipboardHistory:
            shortcutHint(.clipboardHistory)
        case .plainTextPaste:
            shortcutHint(.plainTextPaste)
        case .monitorBrightness:
            MonitorSliders(monitors: state.monitors)
        case .subzeroDimming:
            @Bindable var dimmer = state.dimmer
            VStack(alignment: .leading, spacing: 6) {
                // Dark on the left, bright on the right, like macOS's brightness slider.
                HStack(spacing: 8) {
                    Image(systemName: "moon.fill").font(.caption)
                    Slider(value: Binding(
                        get: { Dimmer.maxAmount - dimmer.amount },
                        set: { dimmer.amount = Dimmer.maxAmount - $0 }
                    ), in: 0...Dimmer.maxAmount)
                        .controlSize(.small)
                    Image(systemName: "sun.max").font(.caption)
                }
                .foregroundStyle(.secondary)
                if state.mediaKeysActive {
                    Text("F1 at lowest brightness dims more. F2 undoes it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Button("Allow Accessibility to use F1 and F2") {
                        Permission.accessibility.request()
                    }
                    .controlSize(.small)
                }
            }
        case .scrollDirection:
            @Bindable var scroll = state.scroll
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Reverse mouse", isOn: $scroll.reverseMouse)
                Toggle("Reverse trackpad", isOn: $scroll.reverseTrackpad)
            }
            .toggleStyle(.checkbox)
            .font(.callout)
        case .windowSnapping:
            @Bindable var drag = state.dragSnapper
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Drag to screen edges", isOn: $drag.isEnabled)
                    .toggleStyle(.checkbox)
                    .font(.callout)
                HStack(spacing: 4) {
                    shortcutHint(.snapLeftHalf)
                    shortcutHint(.snapRightHalf)
                    shortcutHint(.snapMaximize)
                }
            }
        case .cutPasteFiles:
            HStack(spacing: 4) {
                keycap("⌘X")
                Image(systemName: "arrow.right").font(.caption2)
                keycap("⌘V")
            }
            .foregroundStyle(.secondary)
        case .newFileInFinder:
            HStack(spacing: 6) {
                shortcutHint(.newFileInFinder)
                Button("New file") { NewFileInFinder.run() }
                    .controlSize(.small)
            }
        case .archiveBrowsing:
            Button("Open archive…") { ArchiveBrowser.shared.chooseAndOpen() }
                .controlSize(.small)
        case .notch:
            Button("Notch settings…") { SettingsWindow.shared.show(tab: .notch) }
                .controlSize(.small)
        default:
            EmptyView()
        }
    }

    private func shortcutHint(_ action: ShortcutAction) -> some View {
        Button {
            SettingsWindow.shared.show(tab: .shortcuts)
        } label: {
            keycap(state.shortcuts.shortcuts[action]?.display ?? "Set shortcut")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    private func keycap(_ text: String) -> some View {
        Text(text)
            .font(.callout.monospaced())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
    }
}

/// One slider per external monitor, dark on the left like macOS.
private struct MonitorSliders: View {
    let monitors: MonitorBrightness

    var body: some View {
        if monitors.screens.isEmpty {
            Text("No external screens")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(monitors.screens) { screen in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(screen.name).font(.caption)
                            // Only worth a mention when the monitor itself can't change brightness.
                            if screen.method == .software {
                                Text("Dims only")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                                .background(.quaternary, in: Capsule())
                                .help("This screen doesn't take brightness commands, so Brimbar dims the picture instead.")
                            }
                        }
                        HStack(spacing: 8) {
                            Image(systemName: "sun.min").font(.caption)
                            Slider(value: Binding(
                                get: { screen.level },
                                set: { monitors.set($0, for: screen.id) }
                            ), in: 0...1)
                                .controlSize(.small)
                            Image(systemName: "sun.max").font(.caption)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
