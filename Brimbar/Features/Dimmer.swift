import AppKit

/// Dims screens below the lowest brightness.
/// Scales each screen's gamma table, so everything gets darker, the pointer too.
/// Falls back to a see-through black window where gamma doesn't stick
/// (AirPlay, Sidecar, virtual screens) or when Invert Colors is on.
@Observable
final class Dimmer {
    static let maxAmount = 0.9
    /// One brightness key press. 16 presses from no dimming to the darkest.
    static let step = maxAmount / 16
    private static let key = "dimAmount"

    var amount: Double = UserDefaults.standard.object(forKey: Dimmer.key) as? Double ?? 0 {
        didSet {
            UserDefaults.standard.set(amount, forKey: Self.key)
            refresh()
        }
    }

    /// `amount` kept in range, with tiny leftovers counted as none.
    var level: Double {
        let value = min(max(amount, 0), Self.maxAmount)
        return value < 0.005 ? 0 : value
    }

    /// Screens being dimmed with the black window instead of gamma.
    private(set) var overlayScreens: Set<CGDirectDisplayID> = []

    /// Extra brightness per screen, 0.1...1, for monitors Brimbar can only dim in software.
    /// Stacks with Subzero dimming.
    @ObservationIgnored private(set) var screenLevels: [CGDirectDisplayID: Double] = [:]

    /// Subzero dimming switched on.
    @ObservationIgnored private var subzeroOn = false
    /// Observers and the gamma watchdog are running.
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var original: [CGDirectDisplayID: Gamma] = [:]
    @ObservationIgnored private var applied: [CGDirectDisplayID: Gamma] = [:]
    @ObservationIgnored private var overlays: [CGDirectDisplayID: NSWindow] = [:]
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored var forceOverlay = false

    /// Subzero dimming on.
    func start() {
        subzeroOn = true
        refresh()
    }

    /// Subzero dimming off. Per-screen levels keep working.
    func stop() {
        subzeroOn = false
        refresh()
    }

    /// Sets one screen's software brightness, 1 for normal.
    func setLevel(_ value: Double, for id: CGDirectDisplayID) {
        let clamped = min(max(value, 0.1), 1)
        screenLevels[id] = clamped > 0.995 ? nil : clamped
        refresh()
    }

    /// How bright a screen ends up, 0.1...1, from both dimming kinds.
    private func factor(for id: CGDirectDisplayID) -> Double {
        (subzeroOn ? 1 - level : 1) * (screenLevels[id] ?? 1)
    }

    private var needed: Bool {
        (subzeroOn && level > 0) || !screenLevels.isEmpty
    }

    /// Starts or stops the machinery to match what's needed, then applies.
    private func refresh() {
        if needed && !isActive {
            isActive = true
            let rebuild: @Sendable (Notification) -> Void = { [weak self] _ in
                MainActor.assumeIsolated { self?.reset() }
            }
            observers = [
                (NotificationCenter.default, NotificationCenter.default.addObserver(
                    forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: rebuild)),
                (NSWorkspace.shared.notificationCenter, NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: rebuild)),
                (NSWorkspace.shared.notificationCenter, NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main, using: rebuild)),
            ]
            // macOS resets gamma now and then (Night Shift, color profile changes). Put it back.
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.reassert() }
            }
        } else if !needed && isActive {
            isActive = false
            observers.forEach { $0.0.removeObserver($0.1) }
            observers = []
            timer?.invalidate()
            timer = nil
            restoreGamma()
            overlays.values.forEach { $0.orderOut(nil) }
            overlays = [:]
            if !overlayScreens.isEmpty { overlayScreens = [] }
            return
        }
        apply()
    }

    // MARK: Applying

    private func apply() {
        guard isActive else { return }
        let invert = NSWorkspace.shared.accessibilityDisplayShouldInvertColors
        var useOverlay: Set<CGDirectDisplayID> = []

        for screen in NSScreen.screens {
            guard let id = screen.displayID else { continue }
            let factor = factor(for: id)
            if factor >= 0.995 {
                restoreGamma(id)
                continue
            }
            if !invert && !forceOverlay && setGamma(id, factor: factor) {
                continue
            }
            restoreGamma(id)
            useOverlay.insert(id)
            let window = overlays[id] ?? makeOverlay()
            window.setFrame(screen.frame, display: false)
            window.alphaValue = 1 - factor
            window.orderFrontRegardless()
            overlays[id] = window
        }

        for (id, window) in overlays where !useOverlay.contains(id) {
            window.orderOut(nil)
            overlays[id] = nil
        }
        if overlayScreens != useOverlay { overlayScreens = useOverlay }
    }

    /// Screens changed: forget saved tables, let macOS put its own back, then dim again.
    private func reset() {
        let gone = Set(screenLevels.keys).subtracting(NSScreen.screens.compactMap(\.displayID))
        gone.forEach { screenLevels[$0] = nil }
        restoreGamma()
        refresh()
    }

    private func reassert() {
        guard needed else { return }
        for (id, ours) in applied {
            guard let current = Gamma.read(id), !current.isClose(to: ours) else { continue }
            // Someone else set a new table. Treat it as the new base.
            original[id] = current
            applied[id] = nil
        }
        apply()
    }

    private func setGamma(_ id: CGDirectDisplayID, factor: Double) -> Bool {
        if original[id] == nil {
            guard let table = Gamma.read(id) else { return false }
            original[id] = table
        }
        guard let base = original[id] else { return false }
        let scaled = base.scaled(by: Float(factor))
        if let last = applied[id], last.isClose(to: scaled) { return true }
        guard scaled.write(id) else { return false }
        // Some screens accept the call and ignore it. Read back to be sure.
        guard let check = Gamma.read(id), check.isClose(to: scaled) else { return false }
        applied[id] = scaled
        return true
    }

    private func restoreGamma(_ id: CGDirectDisplayID) {
        guard applied[id] != nil || original[id] != nil else { return }
        original[id]?.write(id)
        applied[id] = nil
        original[id] = nil
    }

    private func restoreGamma() {
        let changed = !applied.isEmpty
        applied = [:]
        original = [:]
        if changed { CGDisplayRestoreColorSyncSettings() }
    }

    private func makeOverlay() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return window
    }
}

/// A screen's red, green and blue curves.
struct Gamma {
    var red: [CGGammaValue]
    var green: [CGGammaValue]
    var blue: [CGGammaValue]

    static func read(_ id: CGDirectDisplayID) -> Gamma? {
        let capacity = UInt32(CGDisplayGammaTableCapacity(id))
        guard capacity > 0 else { return nil }
        var r = [CGGammaValue](repeating: 0, count: Int(capacity))
        var g = r, b = r
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, capacity, &r, &g, &b, &count) == .success, count > 0 else { return nil }
        return Gamma(red: Array(r.prefix(Int(count))), green: Array(g.prefix(Int(count))), blue: Array(b.prefix(Int(count))))
    }

    @discardableResult
    func write(_ id: CGDirectDisplayID) -> Bool {
        CGSetDisplayTransferByTable(id, UInt32(red.count), red, green, blue) == .success
    }

    func scaled(by factor: Float) -> Gamma {
        Gamma(red: red.map { $0 * factor }, green: green.map { $0 * factor }, blue: blue.map { $0 * factor })
    }

    func isClose(to other: Gamma) -> Bool {
        guard red.count == other.red.count else { return false }
        let pairs = zip(red, other.red).map { ($0, $1) } + zip(green, other.green).map { ($0, $1) } + zip(blue, other.blue).map { ($0, $1) }
        return pairs.allSatisfy { abs($0 - $1) < 0.01 }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
