import SwiftUI

@main
struct BrimbarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state = AppState.shared

    var body: some Scene {
        MenuBarExtra("Brimbar", systemImage: "tray.full") {
            MenuView()
                .environment(state)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Finder "Open With → Brimbar" or dropping an archive on the app.
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach(ArchiveBrowser.shared.open)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if DebugSnapshot.isRequested {
            DebugSnapshot.runIfRequested()
            return
        }
        #endif

        AppState.shared.start()

        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "didShowWelcome") {
            defaults.set(true, forKey: "didShowWelcome")
            SettingsWindow.shared.show(tab: .permissions)
        }
    }
}
