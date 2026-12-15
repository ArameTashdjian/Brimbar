import AppKit
import Carbon.HIToolbox

/// Makes ⌘X then ⌘V move files in Finder.
/// ⌘X becomes ⌘C, and the next ⌘V becomes ⌥⌘V (Finder's own "Move Item Here").
final class FinderCutPaste {
    private var source: CFRunLoopSource?

    /// Returns false if macOS refused the event tap (no Accessibility permission).
    func start() -> Bool {
        guard CutTap.tap == nil else { return true }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: cutPasteCallback, userInfo: nil
        ) else { return false }

        CutTap.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap = CutTap.tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CutTap.tap = nil
        source = nil
        CutState.clear()
    }
}

enum CutAction: Sendable {
    case pass, copyInstead, moveInstead
}

/// What's been cut. Main thread only.
enum CutState {
    /// Clipboard change count right after Finder copied the cut files.
    private(set) static var cutChangeCount: Int?
    private static var pending = false

    static func clear() {
        cutChangeCount = nil
        pending = false
    }

    static func decide(keyCode: Int, frontmostBundleID: String?, isEditingText: Bool) -> CutAction {
        guard frontmostBundleID == "com.apple.finder", !isEditingText else { return .pass }
        switch keyCode {
        case kVK_ANSI_X:
            pending = true
            cutChangeCount = nil
            // Finder writes the clipboard a moment after ⌘C; note the count once it has.
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                if pending { cutChangeCount = NSPasteboard.general.changeCount }
            }
            return .copyInstead
        case kVK_ANSI_C:
            clear()
            return .pass
        case kVK_ANSI_V:
            // Only move if the clipboard still holds what was cut.
            let stillCut = pending && cutChangeCount == NSPasteboard.general.changeCount
            clear()
            return stillCut ? .moveInstead : .pass
        default:
            return .pass
        }
    }

    /// True while typing in a text field, like renaming a file or searching.
    static func isEditingText() -> Bool {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let role = WindowMover.role(of: focused as! AXUIElement)
        return [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].map { $0 as String }.contains(role)
    }
}

private enum CutTap {
    nonisolated(unsafe) static var tap: CFMachPort?
}

private nonisolated func cutPasteCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = CutTap.tap { CGEvent.tapEnable(tap: tap, enable: true) }
        return Unmanaged.passUnretained(event)
    }
    guard type == .keyDown else { return Unmanaged.passUnretained(event) }

    // Plain ⌘ only: leave ⇧⌘, ⌥⌘, ⌃⌘ alone.
    let flags = event.flags
    guard flags.contains(.maskCommand),
          !flags.contains(.maskShift), !flags.contains(.maskAlternate), !flags.contains(.maskControl)
    else { return Unmanaged.passUnretained(event) }

    let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
    guard [kVK_ANSI_X, kVK_ANSI_C, kVK_ANSI_V].contains(keyCode) else { return Unmanaged.passUnretained(event) }

    // The tap runs on the main run loop.
    let action = MainActor.assumeIsolated {
        CutState.decide(
            keyCode: keyCode,
            frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            isEditingText: CutState.isEditingText()
        )
    }

    switch action {
    case .pass:
        break
    case .copyInstead:
        event.setIntegerValueField(.keyboardEventKeycode, value: Int64(kVK_ANSI_C))
    case .moveInstead:
        event.flags = flags.union(.maskAlternate)
    }
    return Unmanaged.passUnretained(event)
}
