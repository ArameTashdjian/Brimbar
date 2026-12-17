import AppKit
import CoreAudio
import AudioToolbox

/// The Mac's output volume, through Core Audio.
enum SystemVolume {
    static func outputDevice() -> AudioObjectID? {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    /// 0...1, or nil if this device has no volume control (HDMI and some USB audio).
    static var volume: Float? {
        guard let device = outputDevice() else { return nil }
        var address = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func setVolume(_ value: Float) {
        guard let device = outputDevice() else { return }
        var address = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var level = Float32(min(max(value, 0), 1))
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &level)
        if level > 0 && isMuted { setMuted(false) }
    }

    static var isMuted: Bool {
        guard let device = outputDevice() else { return false }
        var address = address(kAudioDevicePropertyMute)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(device, &address) else { return false }
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        return value != 0
    }

    static func setMuted(_ muted: Bool) {
        guard let device = outputDevice() else { return }
        var address = address(kAudioDevicePropertyMute)
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}

/// Built-in display brightness, through macOS's private DisplayServices framework.
nonisolated enum SystemBrightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32

    nonisolated(unsafe) private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getter = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: Get.self) }
    private static let setter = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: Set.self) }

    /// Lowest brightness that still lights the screen. At 0 a MacBook turns its backlight off,
    /// so sub-zero dimming takes over here instead. Same as macOS's lowest key step.
    static let floor: Float = 1.0 / 16

    /// The built-in screen, where brightness keys act.
    static var display: CGDirectDisplayID {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(8, &ids, &count)
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 } ?? CGMainDisplayID()
    }

    static var brightness: Float? { brightness(of: display) }

    static func setBrightness(_ value: Float) { setBrightness(value, for: display) }

    /// Works for the built-in screen and Apple's own monitors (Studio Display, Pro Display XDR).
    static func brightness(of id: CGDirectDisplayID) -> Float? {
        guard let getter else { return nil }
        var value: Float = -1
        return getter(id, &value) == 0 && value >= 0 ? value : nil
    }

    static func setBrightness(_ value: Float, for id: CGDirectDisplayID) {
        _ = setter?(id, min(max(value, 0), 1))
    }
}

/// Catches the volume and brightness keys, changes them itself, and shows the notch popup
/// instead of the macOS one. Needs Accessibility.
final class MediaKeys {
    /// Returns false if macOS refused the event tap (no Accessibility permission).
    func start() -> Bool {
        guard MediaKeyTap.tap == nil else { return true }
        // Built-in Mac keyboards send F1/F2 as key presses (codes 145/144).
        // Other keyboards and the volume keys send "system defined" media events.
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << 14)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: mediaKeyCallback, userInfo: nil
        ) else { return false }
        MediaKeyTap.tap = tap
        // Its own thread: the tap sees every key press, and typing must never wait on the main thread.
        nonisolated(unsafe) let port = tap
        let thread = Thread {
            guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return }
            MediaKeyTap.runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            CFRunLoopRun()
        }
        thread.name = "Brimbar key tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    func stop() {
        if let tap = MediaKeyTap.tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let loop = MediaKeyTap.runLoop { CFRunLoopStop(loop) }
        MediaKeyTap.tap = nil
        MediaKeyTap.runLoop = nil
    }

    enum Key: Int, Sendable {
        case volumeUp = 0, volumeDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
    }

    /// Handles a key press. Returns false to let macOS handle it instead.
    /// `keyboard` is Control held: F1/F2 then change the keyboard light.
    static func handle(_ key: Key, fine: Bool, keyboard: Bool = false) -> Bool {
        let state = AppState.shared
        let notchKeys = state.features.isOn(.notch) && state.notchSettings.mediaKeys
        let step: Float = fine ? 1.0 / 64 : 1.0 / 16

        switch key {
        case .volumeUp, .volumeDown, .mute:
            guard notchKeys, let current = SystemVolume.volume else { return false }
            if key == .mute {
                SystemVolume.setMuted(!SystemVolume.isMuted)
            } else {
                SystemVolume.setVolume((current + (key == .volumeUp ? step : -step)).rounded(toStep: step))
            }
            state.notch.showHUD(.volume(SystemVolume.volume ?? current, muted: SystemVolume.isMuted))
            return true

        case .brightnessUp, .brightnessDown:
            // Control + F1/F2: the keyboard light.
            if keyboard {
                guard state.features.isOn(.keyboardLight), state.keyboardLight.isAvailable else { return false }
                let level = state.keyboardLight.step(up: key == .brightnessUp)
                state.notch.showHUD(.keyboard(Float(level)))
                return true
            }
            // Pointer on an external monitor: change that one.
            if state.features.isOn(.monitorBrightness), let screen = state.monitors.screenUnderPointer {
                let delta = Double(key == .brightnessUp ? step : -step)
                guard let level = state.monitors.step(screen.id, by: delta) else { return false }
                state.notch.showHUD(.brightness(Float(level), dim: 0))
                return true
            }
            guard let current = SystemBrightness.brightness else { return false }
            let dimmer = state.dimmer
            let subzero = state.features.isOn(.subzeroDimming)
            let dimStep = Dimmer.step * (fine ? 0.25 : 1)

            // Like Lunar: only go below zero once brightness is already at the bottom,
            // and on the way up, undo the dimming before real brightness rises.
            // The bottom is the lowest lit level, never 0, which would turn the screen black.
            let floor = SystemBrightness.floor
            if subzero && key == .brightnessDown && current <= floor + 0.001 {
                if current < floor - 0.001 { SystemBrightness.setBrightness(floor) } // Back from black.
                dimmer.amount = min(dimmer.level + dimStep, Dimmer.maxAmount)
            } else if subzero && key == .brightnessDown && current - step < floor + 0.001 {
                // This press would reach 0. Stop at the lowest lit level instead.
                SystemBrightness.setBrightness(floor)
            } else if subzero && key == .brightnessUp && dimmer.level > 0 {
                dimmer.amount = max(dimmer.level - dimStep, 0)
            } else if notchKeys {
                SystemBrightness.setBrightness((current + (key == .brightnessUp ? step : -step)).rounded(toStep: step))
            } else {
                return false // Normal range: let macOS do it, with its own popup.
            }
            state.notch.showHUD(.brightness(SystemBrightness.brightness ?? current, dim: dimmer.level))
            return true
        }
    }
}

private extension Float {
    func rounded(toStep step: Float) -> Float {
        (self / step).rounded() * step
    }
}

private enum MediaKeyTap {
    nonisolated(unsafe) static var tap: CFMachPort?
    nonisolated(unsafe) static var runLoop: CFRunLoop?
    #if DEBUG
    nonisolated(unsafe) static var seen: [String] = []
    #endif
}

/// Runs on the tap thread. Every key that isn't F1/F2 or a media key goes straight through,
/// without touching the main thread. Reads raw event fields instead of making an NSEvent,
/// which can crash off the main thread (Caps Lock).
private nonisolated func mediaKeyCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    let pass = Unmanaged.passUnretained(event)
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = MediaKeyTap.tap { CGEvent.tapEnable(tap: tap, enable: true) }
        return pass
    }
    let fine = event.flags.contains([.maskShift, .maskAlternate])
    let keyboard = event.flags.contains(.maskControl)

    #if DEBUG
    if type == .keyDown, [144, 145].contains(event.getIntegerValueField(.keyboardEventKeycode)) {
        MediaKeyTap.seen.append("keyDown \(event.getIntegerValueField(.keyboardEventKeycode))")
    } else if type.rawValue == 14, event.getIntegerValueField(CGEventField(rawValue: 99)!) == 8 {
        let d = event.getIntegerValueField(CGEventField(rawValue: 149)!)
        MediaKeyTap.seen.append("media key \((d & 0xFFFF_0000) >> 16) \(((d & 0xFF00) >> 8) == 0xA ? "down" : "up")")
    }
    #endif

    if type == .keyDown {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        guard code == 144 || code == 145 else { return pass }
        let key: MediaKeys.Key = code == 144 ? .brightnessUp : .brightnessDown
        let handled = DispatchQueue.main.sync {
            MainActor.assumeIsolated { MediaKeys.handle(key, fine: fine, keyboard: keyboard) }
        }
        return handled ? nil : pass
    }

    guard type.rawValue == 14 else { return pass }
    // Field 99 is the subtype; media keys are 8. Only then is field 149 (data1) safe to read.
    guard event.getIntegerValueField(CGEventField(rawValue: 99)!) == 8 else { return pass }
    let data = event.getIntegerValueField(CGEventField(rawValue: 149)!)
    guard let key = MediaKeys.Key(rawValue: Int((data & 0xFFFF_0000) >> 16)) else { return pass }
    let isDown = ((data & 0xFF00) >> 8) == 0xA
    let handled = DispatchQueue.main.sync {
        MainActor.assumeIsolated { MediaKeys.process(key, isDown: isDown, fine: fine, keyboard: keyboard) }
    }
    return handled ? nil : pass
}

extension MediaKeys {
    #if DEBUG
    static func takeSeen() -> [String] { defer { MediaKeyTap.seen = [] }; return MediaKeyTap.seen }
    #endif

    /// Keys whose last press Brimbar took, so their key-up is taken too.
    private static var taken: Set<Key> = []

    static func process(_ key: Key, isDown: Bool, fine: Bool, keyboard: Bool = false) -> Bool {
        guard isDown else { return taken.remove(key) != nil }
        let handled = handle(key, fine: fine, keyboard: keyboard)
        if handled { taken.insert(key) } else { taken.remove(key) }
        return handled
    }
}
