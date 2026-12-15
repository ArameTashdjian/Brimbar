import AppKit

/// Lets the mouse and trackpad scroll in different directions.
/// macOS ties both to one "natural scrolling" setting; this flips one of them.
@Observable
final class ScrollDirection {
    var reverseMouse: Bool = UserDefaults.standard.object(forKey: "reverseMouse") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(reverseMouse, forKey: "reverseMouse")
            ScrollTap.reverseMouse = reverseMouse
        }
    }

    var reverseTrackpad: Bool = UserDefaults.standard.bool(forKey: "reverseTrackpad") {
        didSet {
            UserDefaults.standard.set(reverseTrackpad, forKey: "reverseTrackpad")
            ScrollTap.reverseTrackpad = reverseTrackpad
        }
    }

    @ObservationIgnored private var source: CFRunLoopSource?

    /// Returns false if macOS refused the event tap (no Accessibility permission).
    func start() -> Bool {
        guard ScrollTap.tap == nil else { return true }
        ScrollTap.reverseMouse = reverseMouse
        ScrollTap.reverseTrackpad = reverseTrackpad

        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: scrollCallback, userInfo: nil
        ) else { return false }

        ScrollTap.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap = ScrollTap.tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        ScrollTap.tap = nil
        source = nil
    }
}

/// State the event tap callback reads. It runs on the main run loop.
private enum ScrollTap {
    nonisolated(unsafe) static var tap: CFMachPort?
    nonisolated(unsafe) static var reverseMouse = true
    nonisolated(unsafe) static var reverseTrackpad = false
}

private nonisolated func scrollCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    // macOS turns slow taps off; turn it back on.
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = ScrollTap.tap { CGEvent.tapEnable(tap: tap, enable: true) }
        return Unmanaged.passUnretained(event)
    }
    guard type == .scrollWheel else { return Unmanaged.passUnretained(event) }

    // Trackpads (and Magic Mouse) send smooth "continuous" scrolls; wheel mice don't.
    let isTrackpad = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
    guard isTrackpad ? ScrollTap.reverseTrackpad : ScrollTap.reverseMouse else {
        return Unmanaged.passUnretained(event)
    }

    for field in [CGEventField.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
                  .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2] {
        event.setIntegerValueField(field, value: -event.getIntegerValueField(field))
    }
    for field in [CGEventField.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2] {
        event.setDoubleValueField(field, value: -event.getDoubleValueField(field))
    }
    return Unmanaged.passUnretained(event)
}
