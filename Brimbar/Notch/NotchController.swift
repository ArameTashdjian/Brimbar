import AppKit
import SwiftUI

/// Which parts of the notch are on. Saved between launches.
@Observable
final class NotchSettings {
    var nowPlaying = flag("notch.nowPlaying") { didSet { save("notch.nowPlaying", nowPlaying) } }
    var shelf = flag("notch.shelf") { didSet { save("notch.shelf", shelf) } }
    var mediaKeys = flag("notch.mediaKeys") { didSet { save("notch.mediaKeys", mediaKeys) } }
    var calendar = flag("notch.calendar") { didSet { save("notch.calendar", calendar) } }
    var battery = flag("notch.battery") { didSet { save("notch.battery", battery) } }

    @ObservationIgnored var onChange: () -> Void = {}

    private static func flag(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    private func save(_ key: String, _ value: Bool) {
        UserDefaults.standard.set(value, forKey: key)
        onChange()
    }
}

enum NotchHUD: Equatable {
    case volume(Float, muted: Bool)
    case brightness(Float, dim: Double)
    case charging(Int, plugged: Bool)
    case keyboard(Float)
}

/// What the notch view draws from.
@Observable
final class NotchModel {
    var isOpen = false
    var hud: NotchHUD?
    var isDropTarget = false
    var notchSize = CGSize(width: 180, height: 32)
    var hasNotch = true

    static let openSize = CGSize(width: 640, height: 176)
    /// Width of the little curves where the panel meets the menu bar.
    static let ear: CGFloat = 8
}

/// The borderless panel that sits over the notch. Never steals focus from your app.
final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    // Let it sit over the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Places the notch panel and opens it on hover or when files are dragged over.
final class NotchController {
    let model = NotchModel()
    private var panel: NotchPanel?
    private var timer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var notchRect = CGRect.zero
    private var hoverSince: Date?
    private var leftSince: Date?
    private var dragBaseline = NSPasteboard(name: .drag).changeCount
    private var hudTask: Task<Void, Never>?

    /// The panel window is bigger than anything it draws, so shapes can grow without resizing it.
    private static let canvas = CGSize(width: 760, height: 260)

    /// False runs the panel only for popups (volume, brightness, charging), with no hover panel.
    var opensOnHover = true {
        didSet { if !opensOnHover && model.isOpen { close() } }
    }

    func start() {
        guard panel == nil else { return }
        let panel = NotchPanel(
            contentRect: NSRect(origin: .zero, size: Self.canvas),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = true

        let host = NSHostingView(rootView: NotchView(model: model).environment(AppState.shared))
        host.frame = NSRect(origin: .zero, size: Self.canvas)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        self.panel = panel

        layout()
        panel.orderFrontRegardless()

        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        panel?.orderOut(nil)
        panel = nil
        model.isOpen = false
        model.hud = nil
    }

    func showHUD(_ hud: NotchHUD) {
        model.hud = hud
        hudTask?.cancel()
        hudTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { model.hud = nil }
        }
    }

    // MARK: Layout

    /// The screen with a notch, or the main screen if none has one.
    static func notchScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
    }

    /// The notch in screen coordinates, or a notch-sized area at the top center if there's no notch.
    static func notchRect(on screen: NSScreen) -> (rect: CGRect, isReal: Bool) {
        let frame = screen.frame
        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let rect = CGRect(x: frame.minX + left.maxX, y: frame.maxY - screen.safeAreaInsets.top,
                              width: right.minX - left.maxX, height: screen.safeAreaInsets.top)
            return (rect, true)
        }
        let menuBar = frame.maxY - screen.visibleFrame.maxY
        let height = max(menuBar, 24)
        return (CGRect(x: frame.midX - 90, y: frame.maxY - height, width: 180, height: height), false)
    }

    private func layout() {
        guard let panel, let screen = Self.notchScreen() else { return }
        let (rect, isReal) = Self.notchRect(on: screen)
        notchRect = rect
        model.notchSize = rect.size
        model.hasNotch = isReal
        panel.setFrame(NSRect(x: rect.midX - Self.canvas.width / 2, y: screen.frame.maxY - Self.canvas.height,
                              width: Self.canvas.width, height: Self.canvas.height), display: true)
    }

    // MARK: Hover and drag

    private func tick() {
        guard opensOnHover else { return }
        let mouse = NSEvent.mouseLocation
        let now = Date.now
        let pressed = NSEvent.pressedMouseButtons & 1 != 0
        let dragCount = NSPasteboard(name: .drag).changeCount
        if !pressed { dragBaseline = dragCount }
        let isDraggingSomething = pressed && dragCount != dragBaseline

        if !model.isOpen {
            // A little wider than the notch, and up to the very top edge.
            let hotZone = notchRect.insetBy(dx: -12, dy: 0).union(
                CGRect(x: notchRect.minX - 12, y: notchRect.maxY - 2, width: notchRect.width + 24, height: 4))
            if hotZone.contains(mouse) {
                hoverSince = hoverSince ?? now
                // Short delay so passing through to the menu bar doesn't open it.
                let wantsDrop = isDraggingSomething && AppState.shared.notchSettings.shelf
                if wantsDrop || now.timeIntervalSince(hoverSince!) > 0.12, !pressed || wantsDrop {
                    open()
                }
            } else {
                hoverSince = nil
            }
        } else {
            let size = NotchModel.openSize
            let openRect = CGRect(x: notchRect.midX - size.width / 2, y: notchRect.maxY - size.height,
                                  width: size.width, height: size.height).insetBy(dx: -14, dy: -14)
            if openRect.contains(mouse) {
                leftSince = nil
            } else {
                leftSince = leftSince ?? now
                if now.timeIntervalSince(leftSince!) > 0.3 { close() }
            }
        }
    }

    private func open() {
        hoverSince = nil
        leftSince = nil
        model.isOpen = true
        panel?.ignoresMouseEvents = false
    }

    private func close() {
        leftSince = nil
        model.isOpen = false
        model.isDropTarget = false
        panel?.ignoresMouseEvents = true
    }
}
