import AppKit

/// The built-in keyboard's backlight: level, adjusting in low light, and turning off when idle.
/// Uses CoreBrightness's KeyboardBrightnessClient, the same control as Control Center.
@Observable
final class KeyboardLight {
    /// 0...1
    private(set) var level: Double = 0
    private(set) var isAuto = false
    /// Seconds without typing before the light turns off. 0 means never.
    private(set) var idleTime: Double = 0
    private(set) var isAvailable = KeyboardLightClient.shared != nil

    static let idleChoices: [(seconds: Double, name: String)] = [
        (5, "5 seconds"), (10, "10 seconds"), (30, "30 seconds"),
        (60, "1 minute"), (300, "5 minutes"), (0, "Never"),
    ]

    @ObservationIgnored private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        refresh()
        // Others change it too (Control Center, the auto setting). Cheap to read.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        guard let client = KeyboardLightClient.shared else { return }
        let new = (Double(client.brightness), client.isAuto, client.idleTime)
        if level != new.0 { level = new.0 }
        if isAuto != new.1 { isAuto = new.1 }
        if idleTime != new.2 { idleTime = new.2 }
    }

    func set(_ value: Double) {
        let value = min(max(value, 0), 1)
        level = value
        KeyboardLightClient.shared?.setBrightness(Float(value))
    }

    /// One key step, snapped to sixteenths like the screen brightness keys.
    /// From off, the first step up goes to a quarter: a sixteenth is too faint to notice.
    @discardableResult
    func step(up: Bool) -> Double {
        refresh()
        let steps = (level * 16).rounded()
        set(up && steps < 1 ? 0.25 : (steps + (up ? 1 : -1)) / 16)
        return level
    }

    func setAuto(_ on: Bool) {
        refresh()
        let wasAuto = isAuto
        isAuto = on
        KeyboardLightClient.shared?.setAuto(on)
        // In a bright room macOS holds the light near 0. Without this it would stay off for good.
        if wasAuto, !on, level < 1.0 / 16 { set(0.5) }
    }

    func setIdleTime(_ seconds: Double) {
        idleTime = seconds
        KeyboardLightClient.shared?.setIdleTime(seconds)
    }
}

/// Calls into the private KeyboardBrightnessClient class for the built-in keyboard.
nonisolated final class KeyboardLightClient: @unchecked Sendable {
    static let shared = KeyboardLightClient()

    private let client: NSObject
    private let keyboard: UInt64

    private typealias GetFloat = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias GetDouble = @convention(c) (AnyObject, Selector, UInt64) -> Double
    private typealias GetBool = @convention(c) (AnyObject, Selector, UInt64) -> Bool
    private typealias SetFloat = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
    private typealias SetDouble = @convention(c) (AnyObject, Selector, Double, UInt64) -> Bool
    private typealias SetBool = @convention(c) (AnyObject, Selector, Bool, UInt64) -> Bool

    private init?() {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil,
              let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        let client = type.init()
        let copyIDs = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard client.responds(to: copyIDs),
              let ids = client.perform(copyIDs)?.takeRetainedValue() as? [NSNumber] else { return nil }
        self.client = client
        let builtIn = NSSelectorFromString("isKeyboardBuiltIn:")
        let pick = ids.first { id in
            client.responds(to: builtIn)
                && unsafeBitCast(client.method(for: builtIn), to: GetBool.self)(client, builtIn, id.uint64Value)
        } ?? ids.first
        guard let pick else { return nil }
        keyboard = pick.uint64Value
    }

    private func call<T>(_ name: String, as type: T.Type) -> (T, Selector)? {
        let selector = NSSelectorFromString(name)
        guard client.responds(to: selector) else { return nil }
        return (unsafeBitCast(client.method(for: selector), to: type), selector)
    }

    var brightness: Float {
        guard let (f, s) = call("brightnessForKeyboard:", as: GetFloat.self) else { return 0 }
        return f(client, s, keyboard)
    }

    var isAuto: Bool {
        guard let (f, s) = call("isAutoBrightnessEnabledForKeyboard:", as: GetBool.self) else { return false }
        return f(client, s, keyboard)
    }

    var idleTime: Double {
        guard let (f, s) = call("idleDimTimeForKeyboard:", as: GetDouble.self) else { return 0 }
        return f(client, s, keyboard)
    }

    func setBrightness(_ value: Float) {
        guard let (f, s) = call("setBrightness:forKeyboard:", as: SetFloat.self) else { return }
        _ = f(client, s, value, keyboard)
    }

    func setAuto(_ on: Bool) {
        guard let (f, s) = call("enableAutoBrightness:forKeyboard:", as: SetBool.self) else { return }
        _ = f(client, s, on, keyboard)
    }

    func setIdleTime(_ seconds: Double) {
        guard let (f, s) = call("setIdleDimTime:forKeyboard:", as: SetDouble.self) else { return }
        _ = f(client, s, seconds, keyboard)
    }
}
