import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case general
    case notch
    case shortcuts
    case permissions

    var id: Self { self }

    var name: String {
        switch self {
        case .general: "General"
        case .notch: "Notch"
        case .shortcuts: "Shortcuts"
        case .permissions: "Permissions"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .notch: "rectangle.topthird.inset.filled"
        case .shortcuts: "command"
        case .permissions: "hand.raised.fill"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .notch: .green
        case .shortcuts: .blue
        case .permissions: .green
        }
    }
}

@Observable
final class SettingsWindow {
    static let shared = SettingsWindow()

    var tab: SettingsTab = .general
    @ObservationIgnored private(set) var window: NSWindow?

    private init() {}

    func show(tab: SettingsTab? = nil) {
        if let tab { self.tab = tab }
        window?.title = self.tab.name
        if window == nil {
            let host = NSHostingController(rootView: SettingsView().environment(AppState.shared))
            host.sceneBridgingOptions = [.toolbars, .title]
            let window = NSWindow(contentViewController: host)
            window.title = self.tab.name
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.setContentSize(NSSize(width: 720, height: 520))
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @Bindable private var settings = SettingsWindow.shared

    var body: some View {
        NavigationSplitView {
            List(SettingsTab.allCases, selection: $settings.tab) { tab in
                Label {
                    Text(tab.name)
                } icon: {
                    IconTile(symbol: tab.symbol, tint: tab.tint, size: 20)
                }
                .tag(tab)
            }
            .navigationSplitViewColumnWidth(190)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
                switch settings.tab {
                case .general: GeneralSettings()
                case .notch: NotchSettingsPage()
                case .shortcuts: ShortcutSettings()
                case .permissions: PermissionsView()
                }
            }
            .navigationTitle(settings.tab.name)
        }
        .frame(minWidth: 640, minHeight: 440)
    }
}

/// A white symbol on a colored rounded square, like System Settings.
struct IconTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 26

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
    }
}

extension Feature {
    var tint: Color {
        switch self {
        case .launcher: .red
        case .notch: .green
        case .clipboardHistory: .blue
        case .plainTextPaste: .indigo
        case .screenText: .blue
        case .subzeroDimming: .purple
        case .monitorBrightness: .orange
        case .keyboardLight: .yellow
        case .windowSnapping: .teal
        case .cutPasteFiles: .pink
        case .newFileInFinder: .cyan
        case .archiveBrowsing: .brown
        case .appVolume: .red
        case .appOutput: .red
        case .scrollDirection: .mint
        case .keepAwake: .yellow
        }
    }
}

// MARK: General

private struct GeneralSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { state.launchAtLogin.isOn },
                    set: { state.launchAtLogin.set($0) }
                )) {
                    Label {
                        Text("Open at login")
                    } icon: {
                        IconTile(symbol: "power", tint: .gray)
                    }
                }
            }

            Section("Features") {
                ForEach(Feature.allCases.filter(\.isBuilt)) { feature in
                    Toggle(isOn: state.features.binding(feature)) {
                        Label {
                            Text(feature.name)
                        } icon: {
                            IconTile(symbol: feature.symbol, tint: feature.tint)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .labelStyle(TileLabelStyle())
    }
}

/// Keeps icon tiles and text aligned in form rows.
struct TileLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.icon
            configuration.title
        }
    }
}

// MARK: Notch

private struct NotchSettingsPage: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var parts = state.notchSettings
        Form {
            Section {
                Toggle(isOn: state.features.binding(.notch)) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Notch")
                            Text("Hover over the notch to open it. Drag files onto it to keep them.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        IconTile(symbol: Feature.notch.symbol, tint: Feature.notch.tint)
                    }
                }
            }

            Section("Show") {
                part("Now playing", "music.note", .pink, $parts.nowPlaying)
                part("Today's events", "calendar", .red, $parts.calendar)
                part("File shelf", "tray.full.fill", .blue, $parts.shelf)
                part("Battery and charging", "battery.75percent", .green, $parts.battery)
                part("Volume and brightness", "speaker.wave.2.fill", .gray, $parts.mediaKeys)
                if state.features.isOn(.notch) && parts.mediaKeys && !state.mediaKeysActive {
                    HStack {
                        Label("Volume and brightness keys need Accessibility.", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Allow") {
                            Permission.accessibility.request()
                            state.applyNotch()
                        }
                    }
                }
            }
            .disabled(!state.features.isOn(.notch))

            if parts.mediaKeys {
                Section {
                    Text("Brightness down past the lowest level keeps dimming with Subzero dimming, when it's on. Hold ⇧⌥ for small steps.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .labelStyle(TileLabelStyle())
    }

    private func part(_ name: String, _ symbol: String, _ tint: Color, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Label { Text(name) } icon: { IconTile(symbol: symbol, tint: tint, size: 22) }
        }
    }
}

// MARK: Shortcuts

private struct ShortcutSettings: View {
    @Environment(AppState.self) private var state

    private let groups: [(title: String, actions: [ShortcutAction])] = [
        ("Launcher", [.launcher]),
        ("Clipboard", [.clipboardHistory, .plainTextPaste, .screenText]),
        ("Windows", [.snapLeftHalf, .snapRightHalf, .snapTopHalf, .snapBottomHalf,
                     .snapTopLeft, .snapTopRight, .snapBottomLeft, .snapBottomRight,
                     .snapMaximize, .snapCenter]),
        ("Finder", [.newFileInFinder]),
        ("Keyboard light", [.keyboardLightUp, .keyboardLightDown]),
        ("Brimbar", [.openSettings]),
    ]

    var body: some View {
        Form {
            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.actions) { action in
                        row(action)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ action: ShortcutAction) -> some View {
        let isOff = action.feature.map { !state.features.isOn($0) } ?? false
        return LabeledContent {
            ShortcutRecorder(
                shortcut: state.shortcuts.shortcuts[action],
                onChange: { state.shortcuts.set($0, for: action) }
            )
        } label: {
            HStack(spacing: 10) {
                if let position = action.snapPosition {
                    SnapIcon(position: position)
                } else if let feature = action.feature {
                    IconTile(symbol: feature.symbol, tint: feature.tint, size: 22)
                } else {
                    IconTile(symbol: "gearshape.fill", tint: .gray, size: 22)
                }
                Text(action.name)
                if isOff {
                    Text("Off")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                        .help("Turn this feature on in General to use this shortcut.")
                }
            }
        }
    }
}

/// A tiny screen with the part the window will fill highlighted.
struct SnapIcon: View {
    let position: SnapPosition

    var body: some View {
        // Work at 100x100 (layout math rounds to whole points), then scale to 0...1.
        let big = position.frame(in: CGRect(x: 0, y: 0, width: 100, height: 100), currentSize: CGSize(width: 50, height: 50))
        let area = CGRect(x: big.minX / 100, y: big.minY / 100, width: big.width / 100, height: big.height / 100)
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(.secondary, lineWidth: 1.2)
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.accentColor)
                    // Snap frames use bottom-left origin; flip for SwiftUI.
                    .frame(width: area.width * (w - 4), height: area.height * (h - 4))
                    .offset(x: 2 + area.minX * (w - 4), y: 2 + (1 - area.maxY) * (h - 4))
            }
        }
        .frame(width: 26, height: 18)
        .padding(.horizontal, -2)
    }
}
