import AppKit
import ApplicationServices

enum Permission: CaseIterable, Identifiable {
    case accessibility

    var id: Self { self }

    var name: String {
        switch self {
        case .accessibility: "Accessibility"
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        }
    }

    /// Short note on which features need it.
    var usedBy: String {
        switch self {
        case .accessibility: "Window snapping, cut and paste, paste as plain text, scroll direction"
        }
    }

    var isGranted: Bool {
        switch self {
        case .accessibility: AXIsProcessTrusted()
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
        }
    }

    func openSettings() {
        let anchor = switch self {
        case .accessibility: "Privacy_Accessibility"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
