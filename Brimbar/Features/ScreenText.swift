import AppKit
import ScreenCaptureKit
import Vision

/// Copy text from screen: drag a box over anything and its text goes to the clipboard.
/// The box is captured with ScreenCaptureKit and read with Vision, all on this Mac.
enum ScreenText {
    private static var overlays: [SelectionWindow] = []

    static func run() {
        guard overlays.isEmpty else { return }
        guard Permission.screenRecording.isGranted else {
            Permission.screenRecording.request()
            return
        }
        overlays = NSScreen.screens.map { screen in
            SelectionWindow(screen: screen) { rect in finish(rect, on: screen) }
        }
        NSApp.activate()
        overlays.forEach { $0.makeKeyAndOrderFront(nil) }
        // Key goes to the screen under the pointer so Esc works there.
        let mouse = NSEvent.mouseLocation
        overlays.first { NSMouseInRect(mouse, $0.frame, false) }?.makeKey()
        NSCursor.crosshair.push()
    }

    /// `rect` is in screen-local points, bottom-left origin. nil means cancelled.
    private static func finish(_ rect: NSRect?, on screen: NSScreen) {
        let windows = overlays
        overlays = []
        NSCursor.pop()
        guard let rect, rect.width >= 4, rect.height >= 4, let id = screen.displayID else {
            windows.forEach { $0.orderOut(nil) }
            return
        }
        // Overlays stay up during the capture (left out of it by window), so they can't
        // show up half-faded in the picture. Hidden right after.
        windows.forEach { ($0.contentView as? SelectionView)?.isDone = true; $0.contentView?.needsDisplay = true }
        let global = rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        let source = displayRect(rect, screenHeight: screen.frame.height)
        Task {
            defer { windows.forEach { $0.orderOut(nil) } }
            do {
                let image = try await capture(source, display: id, scale: screen.backingScaleFactor,
                                              hiding: windows.map(\.windowNumber))
                let lines = try await recognize(image)
                if lines.isEmpty {
                    Toast.show("No text found", symbol: "text.magnifyingglass", below: global)
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
                Toast.show(lines.count == 1 ? "Text copied" : "\(lines.count) lines copied",
                           symbol: "checkmark", below: global)
            } catch {
                NSLog("Brimbar: screen text failed: \(error)")
                Toast.show("Couldn't read the screen", symbol: "exclamationmark.triangle", below: global)
            }
        }
    }

    /// Converts a screen-local rect (bottom-left origin) to the display's top-left origin.
    nonisolated static func displayRect(_ rect: CGRect, screenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: screenHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Captures part of a display at full resolution, leaving out the given windows.
    static func capture(_ rect: CGRect, display id: CGDirectDisplayID, scale: CGFloat,
                        hiding windowNumbers: [Int] = []) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }) else {
            throw CocoaError(.featureUnsupported)
        }
        let hidden = content.windows.filter { windowNumbers.contains(Int($0.windowID)) }
        let filter = SCContentFilter(display: display, excludingWindows: hidden)
        let config = SCStreamConfiguration()
        config.sourceRect = rect
        config.width = Int((rect.width * scale).rounded())
        config.height = Int((rect.height * scale).rounded())
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Text lines in reading order.
    nonisolated static func recognize(_ image: CGImage) async throws -> [String] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        }.value
    }
}

// MARK: Selection overlay

/// Covers one screen. Dims it, and draws the box being dragged. Esc cancels.
private final class SelectionWindow: NSWindow {
    init(screen: NSScreen, done: @escaping (NSRect?) -> Void) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        level = .screenSaver
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        setFrame(screen.frame, display: false)
        contentView = SelectionView(done: done)
    }

    override var canBecomeKey: Bool { true }
}

private final class SelectionView: NSView {
    private let done: (NSRect?) -> Void
    /// Box chosen; ignore further input while the capture runs.
    var isDone = false
    private var start: NSPoint?
    private var current: NSPoint?

    init(done: @escaping (NSRect?) -> Void) {
        self.done = done
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private var selection: NSRect? {
        guard let start, let current else { return nil }
        return NSRect(x: min(start.x, current.x), y: min(start.y, current.y),
                      width: abs(start.x - current.x), height: abs(start.y - current.y)).integral
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.25).setFill()
        bounds.fill()
        guard let selection else { return }
        NSColor.clear.setFill()
        selection.fill(using: .copy)
        let border = NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        NSColor.white.setStroke()
        border.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        guard !isDone else { return }
        start = convert(event.locationInWindow, from: nil)
        current = start
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !isDone, start != nil else { return }
        current = convert(event.locationInWindow, from: nil)
        done(selection)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancel() } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { cancel() }

    private func cancel() {
        guard !isDone else { return }
        isDone = true
        done(nil)
    }
}

// MARK: Toast

/// A small note under the selection that fades away.
enum Toast {
    private static var window: NSPanel?

    static func show(_ text: String, symbol: String, below rect: NSRect) {
        window?.orderOut(nil)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .white
        icon.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 14)
        let size = stack.fittingSize

        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.state = .active
        background.appearance = NSAppearance(named: .darkAqua)
        background.wantsLayer = true
        background.layer?.cornerRadius = size.height / 2
        background.layer?.masksToBounds = true
        background.addSubview(stack)
        stack.frame = background.bounds
        panel.contentView = background

        // Centered under the box, kept on screen.
        var origin = NSPoint(x: rect.midX - size.width / 2, y: rect.minY - size.height - 10)
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) {
            let area = screen.visibleFrame
            origin.x = min(max(origin.x, area.minX + 8), area.maxX - size.width - 8)
            if origin.y < area.minY + 8 { origin.y = min(rect.minY + 10, area.maxY - size.height - 8) }
        }
        panel.setFrameOrigin(origin)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        window = panel
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            guard window === panel else { return }
            await NSAnimationContext.runAnimationGroup { $0.duration = 0.3; panel.animator().alphaValue = 0 }
            if window === panel { panel.orderOut(nil); window = nil }
        }
    }
}
