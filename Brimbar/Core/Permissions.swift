import AppKit
import ApplicationServices

enum Permission: CaseIterable, Identifiable {
    case accessibility
    case screenRecording
    case finderAutomation

    var id: Self { self }

    var name: String {
        switch self {
        case .accessibility: "Accessibility"
        case .screenRecording: "Screen Recording"
        case .finderAutomation: "Finder control"
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        case .screenRecording: "rectangle.dashed.badge.record"
        case .finderAutomation: "folder"
        }
    }

    /// Short note on which features need it.
    var usedBy: String {
        switch self {
        case .accessibility: "Window snapping, cut and paste, plain text paste, mouse scroll direction, brightness, keyboard light and volume keys"
        case .screenRecording: "Copy text from screen"
        case .finderAutomation: "New file in Finder"
        }
    }

    var isGranted: Bool {
        switch self {
        case .accessibility:
            return AXIsProcessTrusted()
        case .screenRecording:
            return CGPreflightScreenCaptureAccess()
        case .finderAutomation:
            guard let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder").aeDesc else { return false }
            return AEDeterminePermissionToAutomateTarget(target, typeWildCard, typeWildCard, false) == noErr
        }
    }

    func request() {
        switch self {
        case .accessibility:
            // Shows the system prompt the first time, then opens the right Settings pane.
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) {
                openSettings()
            }
        case .screenRecording:
            // Shows the system prompt the first time only; after that, Settings.
            if !CGRequestScreenCaptureAccess() { openSettings() }
        case .finderAutomation:
            // Asking waits for the user's answer, so do it off the main thread.
            Task.detached {
                guard let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder").aeDesc else { return }
                let status = AEDeterminePermissionToAutomateTarget(target, typeWildCard, typeWildCard, true)
                if status != noErr {
                    await MainActor.run { Permission.finderAutomation.openSettings() }
                }
            }
        }
    }

    func openSettings() {
        let anchor = switch self {
        case .accessibility: "Privacy_Accessibility"
        case .screenRecording: "Privacy_ScreenCapture"
        case .finderAutomation: "Privacy_Automation"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
