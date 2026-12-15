import Carbon.HIToolbox
import CoreGraphics

enum Keyboard {
    /// Sends ⌘V to the frontmost app. Needs Accessibility.
    static func pressPaste() {
        press(CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
    }

    /// Sends one key press to the frontmost app. Needs Accessibility.
    static func press(_ key: CGKeyCode, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cgAnnotatedSessionEventTap)
        up?.post(tap: .cgAnnotatedSessionEventTap)
    }
}
