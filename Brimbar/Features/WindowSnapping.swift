import AppKit
import ApplicationServices

enum SnapPosition: CaseIterable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case maximize, center

    /// Target frame inside `area`, in Cocoa coordinates (origin bottom-left).
    func frame(in area: CGRect, currentSize: CGSize) -> CGRect {
        let halfW = (area.width / 2).rounded()
        let halfH = (area.height / 2).rounded()
        switch self {
        case .leftHalf: return CGRect(x: area.minX, y: area.minY, width: halfW, height: area.height)
        case .rightHalf: return CGRect(x: area.maxX - halfW, y: area.minY, width: halfW, height: area.height)
        case .topHalf: return CGRect(x: area.minX, y: area.maxY - halfH, width: area.width, height: halfH)
        case .bottomHalf: return CGRect(x: area.minX, y: area.minY, width: area.width, height: halfH)
        case .topLeft: return CGRect(x: area.minX, y: area.maxY - halfH, width: halfW, height: halfH)
        case .topRight: return CGRect(x: area.maxX - halfW, y: area.maxY - halfH, width: halfW, height: halfH)
        case .bottomLeft: return CGRect(x: area.minX, y: area.minY, width: halfW, height: halfH)
        case .bottomRight: return CGRect(x: area.maxX - halfW, y: area.minY, width: halfW, height: halfH)
        case .maximize: return area
        case .center:
            let w = min(currentSize.width, area.width)
            let h = min(currentSize.height, area.height)
            return CGRect(x: (area.midX - w / 2).rounded(), y: (area.midY - h / 2).rounded(), width: w, height: h)
        }
    }

    /// Which snap a drag ending at `point` (Cocoa coords) on `screen` should do, if any.
    static func dragTarget(at point: CGPoint, screenFrame f: CGRect) -> SnapPosition? {
        let edge: CGFloat = 3
        let corner: CGFloat = 80
        let atLeft = point.x <= f.minX + edge
        let atRight = point.x >= f.maxX - edge
        let atTop = point.y >= f.maxY - edge
        let nearTop = point.y >= f.maxY - corner
        let nearBottom = point.y <= f.minY + corner

        if atLeft { return nearTop ? .topLeft : nearBottom ? .bottomLeft : .leftHalf }
        if atRight { return nearTop ? .topRight : nearBottom ? .bottomRight : .rightHalf }
        if atTop { return .maximize }
        return nil
    }
}

/// Moves and resizes other apps' windows through Accessibility.
enum WindowMover {
    /// Height of the main screen: converts between Cocoa (bottom-left) and Accessibility (top-left) coordinates.
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func toAX(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func fromAX(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// The window under a screen point (Cocoa coords), if any.
    static func window(at point: CGPoint) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(primaryHeight - point.y), &element) == .success,
              let element else { return nil }
        if role(of: element) == kAXWindowRole as String { return element }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func role(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
        return value as? String
    }

    /// Window frame in Cocoa coordinates.
    static func frame(of window: AXUIElement) -> CGRect? {
        var posValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let posValue, let sizeValue else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posValue as! AXValue, .cgPoint, &point)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return fromAX(CGRect(origin: point, size: size))
    }

    static func setFrame(_ frame: CGRect, of window: AXUIElement) {
        let ax = toAX(frame)
        var size = ax.size
        var point = ax.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size),
              let pointValue = AXValueCreate(.cgPoint, &point) else { return }
        // Size, move, size again: some apps clamp size to the screen they're on.
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, pointValue)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
    }

    static func screen(containing frame: CGRect) -> NSScreen? {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
    }

    static func snap(_ window: AXUIElement, to position: SnapPosition, on screen: NSScreen? = nil) {
        guard let current = frame(of: window),
              let screen = screen ?? self.screen(containing: current) else { return }
        setFrame(position.frame(in: screen.visibleFrame, currentSize: current.size), of: window)
    }

    static func snapFocused(to position: SnapPosition) {
        guard let window = focusedWindow() else { NSSound.beep(); return }
        snap(window, to: position)
    }
}

/// Snaps a window when you drag it to a screen edge, with a preview while dragging.
@Observable
final class DragSnapper {
    var isEnabled: Bool = UserDefaults.standard.object(forKey: "dragToSnap") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "dragToSnap")
            if isRunning { isEnabled ? attach() : detach() }
        }
    }

    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var window: AXUIElement?
    @ObservationIgnored private var startFrame: CGRect?
    @ObservationIgnored private var target: (SnapPosition, NSScreen)?
    @ObservationIgnored private var lastCheck = Date.distantPast
    @ObservationIgnored private var preview: NSWindow?

    func start() {
        isRunning = true
        if isEnabled { attach() }
    }

    func stop() {
        isRunning = false
        detach()
    }

    private func attach() {
        guard monitors.isEmpty else { return }
        let handlers: [(NSEvent.EventTypeMask, (DragSnapper) -> Void)] = [
            (.leftMouseDown, { $0.mouseDown() }),
            (.leftMouseDragged, { $0.mouseDragged() }),
            (.leftMouseUp, { $0.mouseUp() }),
        ]
        monitors = handlers.compactMap { mask, handler in
            NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
                MainActor.assumeIsolated { if let self { handler(self) } }
            }
        }
    }

    private func detach() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        reset()
    }

    private func mouseDown() {
        reset()
        guard let window = WindowMover.window(at: NSEvent.mouseLocation) else { return }
        self.window = window
        startFrame = WindowMover.frame(of: window)
    }

    private func mouseDragged() {
        guard let window, let startFrame else { return }
        // Accessibility calls are slow; check at most 20 times a second.
        guard Date.now.timeIntervalSince(lastCheck) > 0.05 else { return }
        lastCheck = .now

        // Only snap if the window itself is moving (not a text selection or resize).
        guard let now = WindowMover.frame(of: window), now.origin != startFrame.origin,
              now.size == startFrame.size else { return hidePreview() }

        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(mouse) }),
              let position = SnapPosition.dragTarget(at: mouse, screenFrame: screen.frame) else {
            target = nil
            return hidePreview()
        }
        target = (position, screen)
        showPreview(position.frame(in: screen.visibleFrame, currentSize: now.size))
    }

    private func mouseUp() {
        if let window, let (position, screen) = target {
            WindowMover.snap(window, to: position, on: screen)
        }
        reset()
    }

    private func reset() {
        window = nil
        startFrame = nil
        target = nil
        hidePreview()
    }

    private func showPreview(_ frame: CGRect) {
        let preview = self.preview ?? makePreview()
        self.preview = preview
        preview.setFrame(frame.insetBy(dx: 6, dy: 6), display: true)
        preview.orderFrontRegardless()
    }

    private func hidePreview() {
        preview?.orderOut(nil)
    }

    private func makePreview() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.2).cgColor
        box.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.6).cgColor
        box.layer?.borderWidth = 2
        box.layer?.cornerRadius = 12
        window.contentView = box
        return window
    }
}
