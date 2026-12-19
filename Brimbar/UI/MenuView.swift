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
        case .launcher:
            if SpotlightShortcut.clashes(with: state.shortcuts.shortcuts[.launcher]) {
                Button("Use ⌘Space instead of Spotlight") {
                    SpotlightShortcut.turnOff()
                    state.shortcuts.registerAll()
                }
                .controlSize(.small)
            } else {
                shortcutHint(.launcher)
            }
        case .screenText:
            if Permission.screenRecording.isGranted {
                shortcutHint(.screenText)
            } else {
                Button("Allow Screen Recording") { Permission.screenRecording.request() }
                    .controlSize(.small)
            }
        case .monitorBrightness:
            MonitorSliders(monitors: state.monitors)
        case .keyboardLight:
            VStack(alignment: .leading, spacing: 6) {
                KeyboardLightControls(light: state.keyboardLight)
                if state.mediaKeysActive {
                    Text("⌃F1 dims it, ⌃F2 brightens it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button("Allow Accessibility to use ⌃F1 and ⌃F2") {
                        Permission.accessibility.request()
                    }
                    .controlSize(.small)
                }
            }
        case .appVolume:
            AppAudioList(audio: state.appAudio, showVolume: true, showDevice: state.features.isOn(.appOutput))
        case .appOutput:
            VStack(alignment: .leading, spacing: 8) {
                SystemOutputPicker(audio: state.appAudio)
                // With App volume on, each app's speaker is picked in that list instead.
                if !state.features.isOn(.appVolume) {
                    AppAudioList(audio: state.appAudio, showVolume: false, showDevice: true)
                }
            }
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

/// Where all sound goes, like the Sound menu.
private struct SystemOutputPicker: View {
    let audio: AppAudio

    var body: some View {
        Menu {
            ForEach(audio.devices) { device in
                Button {
                    audio.setSystemOutput(device.id)
                } label: {
                    if device.id == audio.systemOutput {
                        Label(device.name, systemImage: "checkmark")
                    } else {
                        Text(device.name)
                    }
                }
            }
        } label: {
            Label(current?.name ?? "No output", systemImage: current?.symbol ?? "speaker.slash")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(.caption)
    }

    private var current: AudioDevice? { audio.devices.first { $0.id == audio.systemOutput } }
}

/// Apps that play sound, each with a volume slider and/or a speaker choice.
private struct AppAudioList: View {
    let audio: AppAudio
    let showVolume: Bool
    let showDevice: Bool

    var body: some View {
        if !audio.canTap {
            Button("Allow sound access") { audio.requestAccess() }
                .controlSize(.small)
                .help("Needed to change one app's sound. Brimbar never records or saves it.")
        } else if audio.apps.isEmpty {
            Text("Apps appear here once they play sound")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(audio.apps) { app in
                    AppAudioRow(audio: audio, app: app, showVolume: showVolume, showDevice: showDevice)
                }
            }
        }
    }
}

private struct AppAudioRow: View {
    let audio: AppAudio
    let app: AppAudio.App
    let showVolume: Bool
    let showDevice: Bool

    var body: some View {
        let route = audio.route(for: app.id)
        HStack(spacing: 6) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 18, height: 18)
                .opacity(app.isPlaying ? 1 : 0.5)
                .help(app.name)
            if showVolume {
                Button {
                    audio.toggleMute(app.id)
                } label: {
                    Image(systemName: route.muted || route.volume < 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 16)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(route.muted ? "Unmute \(app.name)" : "Mute \(app.name)")
                Slider(value: Binding(
                    get: { route.muted ? 0 : route.volume },
                    set: { audio.setVolume($0, for: app.id) }
                ), in: 0...1)
                    .controlSize(.mini)
            } else {
                Text(app.name)
                    .font(.caption)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            if showDevice {
                DeviceMenu(audio: audio, app: app, selected: route.deviceUID)
            }
            if audio.failed.contains(app.id) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .help("Couldn't change this app's sound.")
            }
        }
    }

    private var icon: NSImage {
        if let icon = NSRunningApplication(processIdentifier: app.pid)?.icon { return icon }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .unixExecutable)
    }
}

/// Picks the speaker for one app. Shows the device's icon to stay small.
private struct DeviceMenu: View {
    let audio: AppAudio
    let app: AppAudio.App
    let selected: String?

    var body: some View {
        Menu {
            Button {
                audio.setDevice(nil, for: app.id)
            } label: {
                if selected == nil { Label("Same as system", systemImage: "checkmark") } else { Text("Same as system") }
            }
            Divider()
            ForEach(audio.devices) { device in
                Button {
                    audio.setDevice(device.uid, for: app.id)
                } label: {
                    if selected == device.uid { Label(device.name, systemImage: "checkmark") } else { Text(device.name) }
                }
            }
        } label: {
            Image(systemName: device?.symbol ?? "speaker.wave.2")
                .foregroundStyle(selected == nil ? Color.secondary : Color.accentColor)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(device.map { "\(app.name) plays on \($0.name)" } ?? "\(app.name) plays on the system output")
    }

    private var device: AudioDevice? { selected.flatMap { uid in audio.devices.first { $0.uid == uid } } }
}

#if DEBUG
/// For test pictures.
struct KeyboardLightPreview: View {
    let light: KeyboardLight
    var body: some View { KeyboardLightControls(light: light) }
}
#endif

/// Keyboard light level, low-light adjusting and the idle timeout.
private struct KeyboardLightControls: View {
    let light: KeyboardLight

    var body: some View {
        if !light.isAvailable {
            Text("No backlit keyboard")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "light.min").font(.caption)
                    Slider(value: Binding(get: { light.level }, set: { light.set($0) }), in: 0...1)
                        .controlSize(.small)
                    Image(systemName: "light.max").font(.caption)
                }
                .foregroundStyle(.secondary)
                Toggle("Adjust in low light", isOn: Binding(get: { light.isAuto }, set: { light.setAuto($0) }))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                Picker("Turn off after", selection: Binding(get: { light.idleTime }, set: { light.setIdleTime($0) })) {
                    ForEach(KeyboardLight.idleChoices, id: \.seconds) { choice in
                        Text(choice.name).tag(choice.seconds)
                    }
                    // A value set elsewhere that isn't in the list.
                    if !KeyboardLight.idleChoices.contains(where: { $0.seconds == light.idleTime }) {
                        Text("\(Int(light.idleTime)) seconds").tag(light.idleTime)
                    }
                }
                .controlSize(.small)
                .font(.caption)
                .fixedSize()
            }
        }
    }
}
