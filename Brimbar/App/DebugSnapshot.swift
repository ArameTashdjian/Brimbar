#if DEBUG
import AppKit
import SwiftUI

/// Debug only.
/// `Brimbar --snapshot <folder>` saves PNGs of the main screens, then quits.
/// `Brimbar --selftest` checks phase 2 features, prints PASS/FAIL lines, then quits.
enum DebugSnapshot {
    static var isRequested: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--snapshot") || args.contains("--selftest")
    }

    static func runIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            Task { await snapshot(to: URL(fileURLWithPath: args[i + 1])) }
        } else if args.contains("--selftest") {
            Task { await selfTest() }
        }
    }

    // MARK: Snapshots

    private static func snapshot(to folder: URL) async {
        let state = AppState.shared

        for (tab, name) in [(SettingsTab.general, "settings-general"), (.permissions, "settings-permissions")] {
            SettingsWindow.shared.show(tab: tab)
            try? await Task.sleep(for: .milliseconds(800))
            if let window = NSApp.windows.first(where: { $0.title == "Brimbar" }) {
                save(window.contentView?.superview, to: folder.appending(path: "\(name).png"))
            }
        }

        // Show built features switched on, without actually running them.
        let before = state.features.enabled
        state.features.onChange = { _, _ in }
        Feature.allCases.filter(\.isBuilt).forEach { state.features.set($0, on: true) }
        await capture(MenuView().environment(state), to: folder.appending(path: "menu.png"))
        Feature.allCases.forEach { state.features.set($0, on: before.contains($0)) }

        let history = ClipboardHistory()
        ["Meeting moved to 3pm", "https://github.com/ArameTashdjian/Brimbar", "brew install --cask brimbar",
         "Thanks, sounds good!"].reversed().forEach(history.record)
        await capture(ClipboardListView(history: history, onPick: { _ in }, onClose: {}),
                      to: folder.appending(path: "clipboard.png"))

        NSApp.terminate(nil)
    }

    private static func capture(_ view: some View, to url: URL) async {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(800))
        save(window.contentView, to: url)
        window.orderOut(nil)
    }

    private static func save(_ view: NSView?, to url: URL) {
        guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    // MARK: Self-test

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }

    private static func selfTest() async {
        let pasteboard = NSPasteboard.general
        let original = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            item.types.forEach { if let d = item.data(forType: $0) { copy.setData(d, forType: $0) } }
            return copy
        }

        // Clipboard history
        let history = ClipboardHistory()
        history.start()
        func copy(_ text: String, concealed: Bool = false) async {
            pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            if concealed { item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) }
            pasteboard.writeObjects([item])
            try? await Task.sleep(for: .milliseconds(700))
        }
        await copy("brimbar-test-alpha")
        await copy("brimbar-test-secret", concealed: true)
        await copy("brimbar-test-beta")
        await copy("brimbar-test-alpha")
        let texts = history.items.map(\.text)
        check("clipboard records copies, newest first, no duplicates",
              texts == ["brimbar-test-alpha", "brimbar-test-beta"], "\(texts)")
        check("clipboard skips password-manager items", !texts.contains("brimbar-test-secret"))
        history.stop()
        check("clipboard clears on stop", history.items.isEmpty)

        pasteboard.clearContents()
        pasteboard.writeObjects(original)

        // Keep awake: shell checks `pmset -g assertions` while we hold it.
        let awake = KeepAwake()
        awake.start()
        print("HOLDING keep-awake"); fflush(stdout)
        try? await Task.sleep(for: .seconds(3))
        awake.stop()

        // Dimming, nearly invisible amount.
        let dimmer = Dimmer()
        let savedAmount = dimmer.amount
        dimmer.amount = 0.03
        dimmer.start()
        let overlays = NSApp.windows.filter { $0.isVisible && $0.ignoresMouseEvents && $0.level.rawValue == Int(CGWindowLevelForKey(.screenSaverWindow)) }
        check("dimming covers every screen", overlays.count == NSScreen.screens.count,
              "\(overlays.count) overlays, \(NSScreen.screens.count) screens")
        check("dimming overlays cover full screen",
              zip(overlays.map(\.frame), NSScreen.screens.map(\.frame)).allSatisfy { a, b in NSScreen.screens.contains { $0.frame == a } })
        dimmer.stop()
        check("dimming removed on stop", NSApp.windows.filter { $0.isVisible && $0.ignoresMouseEvents }.isEmpty)
        dimmer.amount = savedAmount

        // Scroll + paste need Accessibility.
        let trusted = Permission.accessibility.isGranted
        let scroll = ScrollDirection()
        let started = scroll.start()
        check("scroll tap matches Accessibility permission", started == trusted, "trusted=\(trusted) started=\(started)")
        scroll.stop()

        await phase3Tests(trusted: trusted)
        NSApp.terminate(nil)
    }

    private static func phase3Tests(trusted: Bool) async {
        // Snap layouts inside a 1000x800 area.
        let area = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 400, height: 300)
        let expected: [(SnapPosition, CGRect)] = [
            (.leftHalf, CGRect(x: 0, y: 0, width: 500, height: 800)),
            (.rightHalf, CGRect(x: 500, y: 0, width: 500, height: 800)),
            (.topHalf, CGRect(x: 0, y: 400, width: 1000, height: 400)),
            (.bottomHalf, CGRect(x: 0, y: 0, width: 1000, height: 400)),
            (.topLeft, CGRect(x: 0, y: 400, width: 500, height: 400)),
            (.bottomRight, CGRect(x: 500, y: 0, width: 500, height: 400)),
            (.maximize, area),
            (.center, CGRect(x: 300, y: 250, width: 400, height: 300)),
        ]
        let wrong = expected.filter { $0.0.frame(in: area, currentSize: size) != $0.1 }
        check("snap layouts", wrong.isEmpty, wrong.map { "\($0.0)" }.joined(separator: ", "))

        // Drag zones on a 1440x900 screen.
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let zones: [(CGPoint, SnapPosition?)] = [
            (CGPoint(x: 0, y: 450), .leftHalf), (CGPoint(x: 1439, y: 450), .rightHalf),
            (CGPoint(x: 700, y: 899), .maximize), (CGPoint(x: 0, y: 880), .topLeft),
            (CGPoint(x: 1439, y: 10), .bottomRight), (CGPoint(x: 700, y: 450), nil),
        ]
        let badZones = zones.filter { SnapPosition.dragTarget(at: $0.0, screenFrame: screen) != $0.1 }
        check("drag-to-edge zones", badZones.isEmpty, "\(badZones.map(\.0))")

        let r = CGRect(x: 100, y: 200, width: 300, height: 400)
        check("screen coordinate round trip", WindowMover.fromAX(WindowMover.toAX(r)) == r)

        // Shortcuts are only claimed while their feature is on.
        let store = ShortcutStore()
        let probe = ShortcutAction.clipboardHistory.defaultShortcut!
        store.isActive = { _ in false }
        store.registerAll()
        let freeWhenOff = HotKeyCenter.shared.register(probe) {}
        freeWhenOff.map(HotKeyCenter.shared.unregister)
        store.isActive = { _ in true }
        store.registerAll()
        let freeWhenOn = HotKeyCenter.shared.register(probe) {}
        freeWhenOn.map(HotKeyCenter.shared.unregister)
        store.isActive = { _ in false }
        store.registerAll()
        check("shortcut free while feature is off", freeWhenOff != nil)
        check("shortcut claimed while feature is on", freeWhenOn == nil)

        // Cut and paste decisions.
        let pasteboard = NSPasteboard.general
        let original = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            item.types.forEach { if let d = item.data(forType: $0) { copy.setData(d, forType: $0) } }
            return copy
        }
        let finder = "com.apple.finder"
        let x = 7, v = 9 // kVK_ANSI_X, kVK_ANSI_V
        check("⌘X in Finder becomes copy", CutState.decide(keyCode: x, frontmostBundleID: finder, isEditingText: false) == .copyInstead)
        try? await Task.sleep(for: .milliseconds(450))
        check("⌘V after cut becomes move", CutState.decide(keyCode: v, frontmostBundleID: finder, isEditingText: false) == .moveInstead)
        check("second ⌘V is a normal paste", CutState.decide(keyCode: v, frontmostBundleID: finder, isEditingText: false) == .pass)

        _ = CutState.decide(keyCode: x, frontmostBundleID: finder, isEditingText: false)
        try? await Task.sleep(for: .milliseconds(450))
        pasteboard.clearContents()
        pasteboard.setString("copied something else", forType: .string)
        check("no move if clipboard changed since cut", CutState.decide(keyCode: v, frontmostBundleID: finder, isEditingText: false) == .pass)
        pasteboard.clearContents()
        pasteboard.writeObjects(original)

        check("⌘X outside Finder untouched", CutState.decide(keyCode: x, frontmostBundleID: "com.apple.Safari", isEditingText: false) == .pass)
        check("⌘X while renaming untouched", CutState.decide(keyCode: x, frontmostBundleID: finder, isEditingText: true) == .pass)
        CutState.clear()

        // New file naming.
        let dir = FileManager.default.temporaryDirectory.appending(path: "brimbar-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let first = NewFileInFinder.uniqueURL(in: dir, name: "Untitled", ext: "txt")
        FileManager.default.createFile(atPath: first.path, contents: Data())
        let second = NewFileInFinder.uniqueURL(in: dir, name: "Untitled", ext: "txt")
        check("new file names", first.lastPathComponent == "Untitled.txt" && second.lastPathComponent == "Untitled 2.txt",
              "\(first.lastPathComponent), \(second.lastPathComponent)")
        try? FileManager.default.removeItem(at: dir)

        let cut = FinderCutPaste()
        let tapStarted = cut.start()
        check("cut/paste tap matches Accessibility permission", tapStarted == trusted)
        cut.stop()
    }
}
#endif
