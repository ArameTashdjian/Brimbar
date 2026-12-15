import ServiceManagement

@Observable
final class LaunchAtLogin {
    private(set) var isOn = SMAppService.mainApp.status == .enabled

    func set(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("Brimbar: launch at login failed: \(error)")
        }
        isOn = SMAppService.mainApp.status == .enabled
    }
}
