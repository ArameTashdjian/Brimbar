import AppKit

/// Dims every screen below the lowest brightness with a see-through black layer.
@Observable
final class Dimmer {
    static let maxAmount = 0.9
    private static let key = "dimAmount"

    var amount: Double = UserDefaults.standard.object(forKey: Dimmer.key) as? Double ?? 0.4 {
        didSet {
            UserDefaults.standard.set(amount, forKey: Self.key)
            windows.forEach { $0.alphaValue = amount }
        }
    }

    @ObservationIgnored private var windows: [NSWindow] = []
    @ObservationIgnored private var observer: NSObjectProtocol?

    func start() {
        guard observer == nil else { return }
        rebuild()
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
    }

    func stop() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func rebuild() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map(makeOverlay)
    }

    private func makeOverlay(for screen: NSScreen) -> NSWindow {
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.isOpaque = false
        window.hasShadow = false
        window.alphaValue = amount
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.setFrame(screen.frame, display: true)
        window.orderFrontRegardless()
        return window
    }
}
