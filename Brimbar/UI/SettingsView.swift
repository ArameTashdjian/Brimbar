import SwiftUI

enum SettingsTab: Hashable {
    case general
    case permissions
}

@Observable
final class SettingsWindow {
    static let shared = SettingsWindow()

    var tab: SettingsTab = .general
    @ObservationIgnored private var window: NSWindow?

    private init() {}

    func show(tab: SettingsTab? = nil) {
        if let tab { self.tab = tab }
        if window == nil {
            let host = NSHostingController(rootView: SettingsView().environment(AppState.shared))
            let window = NSWindow(contentViewController: host)
            window.title = "Brimbar"
            window.styleMask = [.titled, .closable, .miniaturizable]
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
        TabView(selection: $settings.tab) {
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) {
                GeneralSettings()
            }
            Tab("Permissions", systemImage: "lock.shield", value: SettingsTab.permissions) {
                PermissionsView()
            }
        }
        .frame(width: 480, height: 340)
    }
}

private struct GeneralSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(
                    get: { state.launchAtLogin.isOn },
                    set: { state.launchAtLogin.set($0) }
                ))
            }
            Section("Shortcuts") {
                ForEach(ShortcutAction.allCases) { action in
                    LabeledContent(action.name) {
                        ShortcutRecorder(
                            shortcut: state.shortcuts.shortcuts[action],
                            onChange: { state.shortcuts.set($0, for: action) }
                        )
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
