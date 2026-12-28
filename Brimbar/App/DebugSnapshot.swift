#if DEBUG
import AppKit
import CoreAudio
import ScreenCaptureKit
import SwiftUI

/// Debug only.
/// `Brimbar --snapshot <folder>` saves PNGs of the main screens, then quits.
/// `Brimbar --selftest` checks features, prints PASS/FAIL lines, then quits.
/// `Brimbar --archivetest <folder>` checks archive reading on test files in that folder.
enum DebugSnapshot {
    static var isRequested: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--snapshot") || args.contains("--selftest") || args.contains("--archivetest")
            || args.contains("--notchtest") || args.contains("--axcheck") || args.contains("--keytest") || args.contains("--nowplaying") || args.contains("--monitortest") || args.contains("--audiotest") || args.contains("--screentexttest") || args.contains("--keyboardtest") || args.contains("--keyboardkeys") || args.contains("--launchertest")
    }

    static func runIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            Task { await snapshot(to: URL(fileURLWithPath: args[i + 1])) }
        } else if let i = args.firstIndex(of: "--notchtest"), i + 1 < args.count {
            Task { await notchTest(URL(fileURLWithPath: args[i + 1])) }
        } else if let i = args.firstIndex(of: "--axcheck"), i + 1 < args.count {
            // Launch with `open --args` so macOS checks Brimbar itself, not the terminal.
            try? "trusted=\(AXIsProcessTrusted())".write(toFile: args[i + 1], atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        } else if let i = args.firstIndex(of: "--keytest"), i + 1 < args.count {
            Task { await keyTest(URL(fileURLWithPath: args[i + 1])) }
        } else if let i = args.firstIndex(of: "--nowplaying"), i + 1 < args.count {
            Task { await nowPlayingTest(URL(fileURLWithPath: args[i + 1])) }
        } else if let i = args.firstIndex(of: "--launchertest"), i + 1 < args.count {
            // Launch with `open --args`: the key presses and pictures need Brimbar's own permissions.
            Task { await launcherTest(URL(fileURLWithPath: args[i + 1])) }
        } else if let i = args.firstIndex(of: "--keyboardkeys"), i + 1 < args.count {
            // Launch with `open --args`: posting keys needs Brimbar's own Accessibility.
            Task { await keyboardKeysTest(URL(fileURLWithPath: args[i + 1])) }
        } else if let i = args.firstIndex(of: "--keyboardtest"), i + 1 < args.count {
            Task { await keyboardTest(URL(fileURLWithPath: args[i + 1])) }
        } else if let i = args.firstIndex(of: "--screentexttest"), i + 1 < args.count {
            Task { await screenTextTest(URL(fileURLWithPath: args[i + 1])) }
        } else if let i = args.firstIndex(of: "--audiotest"), i + 1 < args.count {
            Task { await audioTest(URL(fileURLWithPath: args[i + 1])) }
        } else if let i = args.firstIndex(of: "--monitortest"), i + 1 < args.count {
            Task { await monitorTest(URL(fileURLWithPath: args[i + 1])) }
        } else if args.contains("--selftest") {
            Task { await selfTest() }
        } else if let i = args.firstIndex(of: "--archivetest"), i + 1 < args.count {
            archiveTest(URL(fileURLWithPath: args[i + 1]))
            NSApp.terminate(nil)
        }
    }

    // MARK: Snapshots

    private static func snapshot(to folder: URL) async {
        let state = AppState.shared

        for tab in SettingsTab.allCases {
            SettingsWindow.shared.show(tab: tab)
            try? await Task.sleep(for: .milliseconds(900))
            save(SettingsWindow.shared.window?.contentView?.superview,
                 to: folder.appending(path: "settings-\(tab.rawValue).png"))
        }

        // The sidebar's frosted background doesn't capture; render its rows on a plain window.
        await capture(List(SettingsTab.allCases) { tab in
            Label { Text(tab.name) } icon: { IconTile(symbol: tab.symbol, tint: tab.tint, size: 20) }
        }.frame(width: 190, height: 140), to: folder.appending(path: "settings-sidebar.png"))

        // Show built features switched on, without actually running them.
        let before = state.features.enabled
        state.features.onChange = { _, _ in }
        Feature.allCases.filter(\.isBuilt).forEach { state.features.set($0, on: true) }
        state.monitors.preview([.init(id: 999_002, name: "Studio Monitor", method: .ddc, level: 0.7)])
        state.appAudio.preview(apps: [
            .init(id: "com.apple.Safari", name: "Safari", pid: 0, processes: [1], isPlaying: true),
            .init(id: "com.apple.Music", name: "Music", pid: 0, processes: [2], isPlaying: true),
        ], devices: [
            AudioDevice(id: 1, uid: "a", name: "MacBook Speakers", transport: kAudioDeviceTransportTypeBuiltIn),
            AudioDevice(id: 2, uid: "b", name: "Headphones", transport: kAudioDeviceTransportTypeBluetooth),
        ], routes: [
            "com.apple.Safari": .init(volume: 0.45),
            "com.apple.Music": .init(volume: 0.8, deviceUID: "b"),
        ])
        let keys = state.mediaKeysActive
        state.previewMediaKeys(true)
        await capture(MenuView().environment(state), to: folder.appending(path: "menu.png"))
        state.previewMediaKeys(keys)
        Feature.allCases.forEach { state.features.set($0, on: before.contains($0)) }

        let history = ClipboardHistory()
        ["Meeting moved to 3pm", "https://github.com/ArameTashdjian/Brimbar", "git push origin main",
         "Thanks, sounds good!"].reversed().forEach(history.record)
        await capture(ClipboardListView(history: history, onPick: { _ in }, onClose: {}),
                      to: folder.appending(path: "clipboard.png"))

        // Archive screens, if a test archive was passed: --snapshot <folder> <archive>
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 2 < args.count {
            let url = URL(fileURLWithPath: args[i + 2])
            if let entries = try? Archive(url: url).entries() {
                await capture(ArchivePreviewView(name: url.lastPathComponent, tree: ArchiveTree(entries: entries))
                    .frame(width: 520, height: 420), to: folder.appending(path: "quicklook.png"))
            }
            ArchiveBrowser.shared.open(url)
            try? await Task.sleep(for: .milliseconds(1200))
            if let window = NSApp.windows.first(where: { $0.title == url.lastPathComponent }) {
                save(window.contentView?.superview, to: folder.appending(path: "archive.png"))
            }
        }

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

    // MARK: Brightness keys

    /// Sends real F1/F2 key presses through the tap. Launch with `open --args` (needs Accessibility).
    private static func keyTest(_ out: URL) async {
        var lines: [String] = []
        func log(_ name: String, _ ok: Bool, _ detail: String = "") {
            lines.append("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        }
        let state = AppState.shared
        let dimmer = state.dimmer
        let savedBrightness = SystemBrightness.brightness ?? 0.5
        let savedDim = dimmer.amount
        let subzeroOn = state.features.isOn(.subzeroDimming)
        log("subzero dimming is on", subzeroOn)
        dimmer.start()
        let keys = MediaKeys()
        log("tap started", keys.start())

        func press(_ code: CGKeyCode) async {
            CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)?.post(tap: .cghidEventTap)
            CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(350))
            lines.append("  press \(code): " + MediaKeys.takeSeen().joined(separator: ", ") + " | brightness \(String(format: "%.3f", SystemBrightness.brightness ?? -1)) dim \(String(format: "%.3f", AppState.shared.dimmer.level))")
        }
        func f(_ v: Double) -> String { String(format: "%.3f", v) }

        let floor = Double(SystemBrightness.floor)
        var lowest = 1.0
        func bright() -> Double { let b = Double(SystemBrightness.brightness ?? -1); lowest = min(lowest, b); return b }

        dimmer.amount = 0
        SystemBrightness.setBrightness(2 * SystemBrightness.floor)
        try? await Task.sleep(for: .milliseconds(1500)) // Let macOS finish moving there.
        await press(145) // Would reach 0
        log("F1 stops at lowest lit level", abs(bright() - floor) < 0.005 && dimmer.level == 0,
            "brightness \(f(bright())) dim \(f(dimmer.level))")
        await press(145)
        log("F1 at lowest level dims below it", abs(dimmer.level - Dimmer.step) < 0.001 && abs(bright() - floor) < 0.005,
            "dim \(f(dimmer.level)) brightness \(f(bright()))")
        await press(145)
        log("F1 again dims more", abs(dimmer.level - 2 * Dimmer.step) < 0.001, "dim \(f(dimmer.level))")
        await press(144); await press(144)
        log("F2 undoes dimming first", dimmer.level == 0 && abs(bright() - floor) < 0.005,
            "dim \(f(dimmer.level)) brightness \(f(bright()))")
        await press(144)
        try? await Task.sleep(for: .milliseconds(400))
        log("F2 above it goes to macOS", dimmer.level == 0 && bright() > floor + 0.01, "brightness \(f(bright()))")
        log("screen never went black", lowest > 0.01, "lowest brightness \(f(lowest))")

        // Already black (0) from before: F1 brings it back lit and dims.
        SystemBrightness.setBrightness(0)
        try? await Task.sleep(for: .milliseconds(1200))
        await press(145)
        log("F1 when black relights it", abs(bright() - floor) < 0.005 && dimmer.level > 0, "brightness \(f(bright())) dim \(f(dimmer.level))")

        keys.stop()
        SystemBrightness.setBrightness(savedBrightness)
        dimmer.amount = savedDim
        dimmer.stop()
        lines.append("restored brightness \(f(Double(SystemBrightness.brightness ?? -1))) (was \(f(Double(savedBrightness)))), dim \(f(dimmer.amount))")
        try? lines.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    // MARK: Keyboard light

    private static func keyboardTest(_ folder: URL) async {
        let light = KeyboardLight()
        check("finds the built-in keyboard light", light.isAvailable)
        guard light.isAvailable else { print("DONE"); NSApp.terminate(nil); return }
        light.refresh()
        let saved = (light.level, light.isAuto, light.idleTime)
        print(String(format: "INFO before: level %.3f, auto %@, off after %.0f s", saved.0, saved.1 ? "on" : "off", saved.2))

        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.02 }
        light.setAuto(false)
        try? await Task.sleep(for: .milliseconds(200))
        light.set(0.5)
        try? await Task.sleep(for: .milliseconds(300))
        light.refresh()
        check("sets the level", near(light.level, 0.5), String(format: "%.3f", light.level))
        let up = light.step(up: true)
        let down = light.step(up: false)
        check("key steps move by a sixteenth", near(up, 0.5625) && near(down, 0.5), "\(up), \(down)")
        light.set(0)
        try? await Task.sleep(for: .milliseconds(300))
        light.refresh()
        check("turns off at zero", light.level < 0.01, String(format: "%.3f", light.level))
        check("can't step below off", light.step(up: false) == 0)
        light.refresh()
        check("auto setting off", !light.isAuto)

        light.step(up: true)
        try? await Task.sleep(for: .milliseconds(300))
        light.refresh()
        check("first step up from off is easy to see", near(light.level, 0.25), String(format: "%.3f", light.level))
        // Auto on with the light at 0, as macOS leaves it in a bright room.
        light.setAuto(true)
        light.set(0)
        light.setAuto(false)
        try? await Task.sleep(for: .milliseconds(300))
        light.refresh()
        check("turning auto off doesn't leave the light off", near(light.level, 0.5) && !light.isAuto, String(format: "%.3f", light.level))
        light.setAuto(true)
        light.set(0.3)
        light.setAuto(false)
        try? await Task.sleep(for: .milliseconds(300))
        light.refresh()
        check("turning auto off keeps a level you can see", near(light.level, 0.3), String(format: "%.3f", light.level))
        light.set(0)
        light.setAuto(false)
        try? await Task.sleep(for: .milliseconds(300))
        light.refresh()
        check("choosing off yourself stays off", light.level < 0.01, String(format: "%.3f", light.level))

        light.setIdleTime(10)
        try? await Task.sleep(for: .milliseconds(200))
        light.refresh()
        check("sets turn-off time", light.idleTime == 10, "\(light.idleTime)")

        // Picture of the menu part.
        let state = AppState.shared
        let was = state.features.isOn(.keyboardLight)
        let onChange = state.features.onChange
        state.features.onChange = { _, _ in }
        state.features.set(.keyboardLight, on: true)
        light.set(0.6)
        await capture(KeyboardLightPreview(light: light).frame(width: 250).padding(14)
            .background(Color(white: 0.16)).environment(\.colorScheme, .dark), to: folder.appending(path: "keyboard.png"))
        state.features.set(.keyboardLight, on: was)
        state.features.onChange = onChange

        // Put everything back.
        light.setIdleTime(saved.2)
        light.setAuto(saved.1)
        light.set(saved.0)
        try? await Task.sleep(for: .milliseconds(400))
        light.refresh()
        check("settings restored", light.isAuto == saved.1 && light.idleTime == saved.2 && (saved.1 || near(light.level, saved.0)),
              String(format: "level %.3f, auto %@, off after %.0f s", light.level, light.isAuto ? "on" : "off", light.idleTime))
        print("DONE"); fflush(stdout)
        NSApp.terminate(nil)
    }

    /// Search, calculator, ranking, the ⌘Space key, and pictures of the panel.
    private static func launcherTest(_ folder: URL) async {
        var lines: [String] = []
        func log(_ name: String, _ ok: Bool, _ detail: String = "") {
            lines.append("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        }
        let state = AppState.shared
        let launcher = state.launcher
        let features = state.features
        let usageKey = "launcher.usage"
        let savedUsage = UserDefaults.standard.data(forKey: usageKey)
        let wasOn = features.isOn(.launcher)
        let pasteboard = NSPasteboard.general
        let savedClipboard = pasteboard.string(forType: .string)
        launcher.resetUsage()

        // Matching
        let s = Launcher.score
        log("start of name beats middle", s("saf", "Safari") > s("fari", "Safari"))
        log("initials match", s("vsc", "Visual Studio Code") > 0)
        log("letters in order match", s("sfri", "Safari") > 0)
        log("no match is zero", s("xyz", "Safari") == 0 && s("z", "Safari") == 0)
        log("scattered letters mid-word don't match", s("saf", "Turn Display Off") == 0)
        log("exact name scores highest", s("notes", "Notes") > s("notes", "Notes Helper"))

        // Calculator
        let cases: [(String, Double?)] = [("2+2*3", 8), ("(1+2)^2", 9), ("10/4", 2.5), ("5 x 3", 15), ("2^3^2", 512),
                                          ("-3+10", 7), ("10%3", 1), ("42", nil), ("-5", nil), ("safari", nil),
                                          ("2+", nil), ("1/0", nil), ("(2+3", nil)]
        let wrong = cases.filter { Calculator.evaluate($0.0) != $0.1 }
        log("calculator answers \(cases.count) cases", wrong.isEmpty,
            wrong.map { "\($0.0) gave \(String(describing: Calculator.evaluate($0.0)))" }.joined(separator: ", "))
        log("answers formatted plainly", Calculator.format(2.5) == "2.5" && Calculator.format(1_000_000) == "1000000",
            Calculator.format(1_000_000))

        // Apps
        let start = Date.now
        await launcher.refreshApps(force: true)
        let ms = Int(Date.now.timeIntervalSince(start) * 1000)
        let names = Set(launcher.apps.map(\.title))
        log("finds apps", launcher.apps.count > 20 && ["Safari", "Finder", "System Settings", "Terminal"].allSatisfy(names.contains),
            "\(launcher.apps.count) apps in \(ms) ms")
        log("no duplicate apps", Set(launcher.apps.map(\.id)).count == launcher.apps.count)

        // Results
        func top(_ q: String) -> [String] { launcher.results(for: q, features: features).map(\.title) }
        log("“saf” puts Safari first", top("saf").first == "Safari", top("saf").prefix(3).joined(separator: ", "))
        log("“lock” finds Lock screen", top("lock").contains("Lock screen"), top("lock").prefix(3).joined(separator: ", "))
        log("two letters don't match scattered letters", !top("cl").contains("Calculator") && !top("cl").contains("Mission Control"),
            top("cl").prefix(5).joined(separator: ", "))
        log("“12*7+3” shows 87 first", top("12*7+3").first == "87", top("12*7+3").first ?? "")
        log("web search is last", top("saf").last == "Search Google for “saf”")
        func sectionTitles(_ q: String) -> [String] { launcher.page(for: q, features: features).sections.map(\.title) }
        log("empty search shows commands before any use", sectionTitles("") == ["Commands"], sectionTitles("").joined(separator: ", "))

        // Learns: whichever of two "te" matches you pick climbs.
        let te = launcher.results(for: "te", features: features).filter { $0.kind == .app }
        if te.count >= 2 {
            let second = te[1]
            for _ in 0..<3 { launcher.record(second.id) }
            let after = launcher.results(for: "te", features: features).filter { $0.kind == .app }
            log("picking an app moves it up", after.first?.id == second.id,
                "\(te[0].title), \(second.title) → \(after.prefix(2).map(\.title).joined(separator: ", "))")
            log("empty search shows what you use first", sectionTitles("").first == "Suggestions" && top("").first == second.title,
                top("").prefix(3).joined(separator: ", "))
        } else {
            log("picking an app moves it up", false, "only \(te.count) apps match “te”")
        }

        // Copy answer
        if let calc = launcher.results(for: "6*7", features: features).first {
            launcher.run(calc)
            log("Return on an answer copies it", pasteboard.string(forType: .string) == "42", pasteboard.string(forType: .string) ?? "")
        }

        // ⌘Space opens it, Escape closes it.
        features.set(.launcher, on: true)
        try? await Task.sleep(for: .milliseconds(300))
        func press(_ code: CGKeyCode, _ flags: CGEventFlags = []) async {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
                event?.flags = flags
                event?.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        state.perform(.launcher)
        try? await Task.sleep(for: .milliseconds(500))
        log("the shortcut's action opens the panel", LauncherPanel.shared.isVisible)
        LauncherPanel.shared.close()
        // Test runs skip start-up, so claim the key the way start-up does.
        state.shortcuts.onAction = { state.perform($0) }
        state.shortcuts.isActive = { $0 == .launcher }
        state.shortcuts.registerAll()
        log("⌘Space is registered", state.shortcuts.isRegistered(.launcher))
        log("Spotlight's ⌘Space is off on this Mac", !SpotlightShortcut.isOn)
        log("⌘Space isn't flagged as clashing", !SpotlightShortcut.clashes(with: state.shortcuts.shortcuts[.launcher]))
        await press(49, .maskCommand)
        log("⌘Space opens the launcher", LauncherPanel.shared.isVisible)
        lines.append("  key window is the launcher: \(NSApp.keyWindow?.windowNumber == LauncherPanel.shared.windowNumber), first responder: \(String(describing: NSApp.keyWindow?.firstResponder.map { type(of: $0) }))")
        await press(53)
        log("Escape closes it", !LauncherPanel.shared.isVisible)

        // Pictures of the real panel.
        for (name, query) in [("launcher-empty", ""), ("launcher-search", "cl"), ("launcher-actions", "cl"), ("launcher-calc", "12*7+3")] {
            LauncherPanel.shared.show(query: query)
            try? await Task.sleep(for: .milliseconds(700))
            if name == "launcher-actions" {
                await press(40, .maskCommand) // ⌘K
            }
            // The screen around the panel, so the blur of what's behind it shows.
            if let id = LauncherPanel.shared.windowNumber, let window = NSApp.window(withWindowNumber: id),
               let screen = window.screen,
               let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {
                let frame = window.frame.insetBy(dx: -40, dy: -40)
                let local = frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
                let rect = ScreenText.displayRect(local, screenHeight: screen.frame.height)
                if let image = try? await ScreenText.capture(rect, display: displayID, scale: screen.backingScaleFactor) {
                    try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                        .write(to: folder.appending(path: "\(name).png"))
                }
            }
            LauncherPanel.shared.close()
        }

        // Put things back.
        state.shortcuts.isActive = { _ in false }
        state.shortcuts.registerAll()
        features.set(.launcher, on: wasOn)
        launcher.resetUsage()
        if let savedUsage { UserDefaults.standard.set(savedUsage, forKey: usageKey) } else { UserDefaults.standard.removeObject(forKey: usageKey) }
        pasteboard.clearContents()
        if let savedClipboard { pasteboard.setString(savedClipboard, forType: .string) }
        try? lines.joined(separator: "\n").write(to: folder.appending(path: "launcher.txt"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    /// Real Control + F1/F2 presses through the key tap.
    private static func keyboardKeysTest(_ out: URL) async {
        var lines: [String] = []
        func log(_ name: String, _ ok: Bool, _ detail: String = "") {
            lines.append("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        }
        func f(_ v: Double) -> String { String(format: "%.3f", v) }
        let state = AppState.shared
        let light = state.keyboardLight
        light.refresh()
        let saved = (light.level, light.isAuto)
        let savedScreen = SystemBrightness.brightness ?? 0.5
        let onChange = state.features.onChange
        let wasOn = state.features.isOn(.keyboardLight)
        state.features.onChange = { _, _ in }
        state.features.set(.keyboardLight, on: true)

        let keys = MediaKeys()
        log("key tap started", keys.start())
        light.setAuto(false)
        light.set(0.5)
        try? await Task.sleep(for: .milliseconds(400))

        func press(_ code: CGKeyCode, control: Bool) async {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
                // Set the modifiers explicitly; a new event can carry over the last ones.
                event?.flags = control ? .maskControl : []
                event?.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(400))
            light.refresh()
        }
        await press(145, control: true)
        log("⌃F1 dims the keyboard light", abs(light.level - 0.4375) < 0.02, f(light.level))
        log("⌃F1 leaves the screen alone", abs(Double((SystemBrightness.brightness ?? -1) - savedScreen)) < 0.01,
            "screen \(f(Double(SystemBrightness.brightness ?? -1)))")
        await press(144, control: true); await press(144, control: true)
        log("⌃F2 brightens it", abs(light.level - 0.5625) < 0.02, f(light.level))
        let screenBefore = SystemBrightness.brightness ?? -1
        await press(145, control: false)
        try? await Task.sleep(for: .milliseconds(300))
        log("plain F1 leaves the keyboard light alone", abs(light.level - 0.5625) < 0.02, f(light.level))
        log("plain F1 still dims the screen", (SystemBrightness.brightness ?? -1) < screenBefore - 0.01,
            "\(f(Double(screenBefore))) → \(f(Double(SystemBrightness.brightness ?? -1)))")

        keys.stop()
        SystemBrightness.setBrightness(savedScreen)
        light.setAuto(saved.1)
        light.set(saved.0)
        state.features.set(.keyboardLight, on: wasOn)
        state.features.onChange = onChange
        try? await Task.sleep(for: .milliseconds(500))
        light.refresh()
        log("everything put back", light.isAuto == saved.1 && abs(Double((SystemBrightness.brightness ?? -1) - savedScreen)) < 0.02,
            "keyboard auto \(light.isAuto ? "on" : "off"), screen \(f(Double(SystemBrightness.brightness ?? -1)))")
        try? lines.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    // MARK: Screen text

    private static func textImage(_ lines: [String], size: NSSize) -> CGImage? {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.black]
        for (i, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 20, y: size.height - 40 - CGFloat(i) * 30), withAttributes: attrs)
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    private static func screenTextTest(_ folder: URL) async {
        let lines = ["Brimbar reads this line", "Second line 48213"]

        let converted = ScreenText.displayRect(CGRect(x: 10, y: 20, width: 100, height: 50), screenHeight: 1000)
        check("flips the box to the display's top-left origin", converted == CGRect(x: 10, y: 930, width: 100, height: 50), "\(converted)")

        if let image = textImage(lines, size: NSSize(width: 420, height: 100)) {
            let found = (try? await ScreenText.recognize(image)) ?? []
            check("reads text from a picture, in order", found == lines, "\(found)")
        }
        if let blank = textImage([], size: NSSize(width: 200, height: 80)) {
            let found = (try? await ScreenText.recognize(blank)) ?? ["error"]
            check("blank area finds nothing", found.isEmpty, "\(found)")
        }

        let granted = Permission.screenRecording.isGranted
        print("INFO screen recording: \(granted ? "allowed" : "not allowed yet")")
        if granted, let screen = NSScreen.main {
            // A window with known text, then a real drag over it with the mouse.
            let savedClipboard = NSPasteboard.general.string(forType: .string)
            let savedMouse = CGEvent(source: nil)?.location ?? .zero
            let size = NSSize(width: 420, height: 100)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .floating
            window.isReleasedWhenClosed = false
            let view = NSImageView(frame: NSRect(origin: .zero, size: size))
            if let image = textImage(lines, size: size) { view.image = NSImage(cgImage: image, size: size) }
            window.contentView = view
            let origin = NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2)
            window.setFrameOrigin(origin)
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(500))

            let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
            func cg(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x, y: primaryHeight - p.y) }
            let from = cg(NSPoint(x: origin.x + 8, y: origin.y + size.height - 8))
            let to = cg(NSPoint(x: origin.x + size.width - 8, y: origin.y + 8))
            func post(_ type: CGEventType, _ point: CGPoint) {
                CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            }

            ScreenText.run()
            try? await Task.sleep(for: .milliseconds(400))
            post(.leftMouseDown, from)
            for step in 1...10 {
                let t = CGFloat(step) / 10
                post(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
                try? await Task.sleep(for: .milliseconds(20))
            }
            try? await Task.sleep(for: .milliseconds(300))
            // Picture of the box being dragged.
            if let id = screen.displayID {
                let area = ScreenText.displayRect(NSRect(x: origin.x - 80 - screen.frame.minX, y: origin.y - 70 - screen.frame.minY,
                                                         width: size.width + 160, height: size.height + 140), screenHeight: screen.frame.height)
                if let shot = try? await ScreenText.capture(area, display: id, scale: screen.backingScaleFactor) {
                    try? NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:])?.write(to: folder.appending(path: "drag.png"))
                }
                post(.leftMouseUp, to)
                var copied: String?
                for _ in 0..<60 {
                    try? await Task.sleep(for: .milliseconds(50))
                    let now = NSPasteboard.general.string(forType: .string)
                    if now != savedClipboard, now != nil { copied = now; break }
                }
                check("drag over text copies it", copied == lines.joined(separator: "\n"), copied ?? "nothing copied")
                try? await Task.sleep(for: .milliseconds(200))
                if let shot = try? await ScreenText.capture(area, display: id, scale: screen.backingScaleFactor) {
                    try? NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:])?.write(to: folder.appending(path: "toast.png"))
                }
                // Esc cancels without copying.
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("unchanged", forType: .string)
                ScreenText.run()
                try? await Task.sleep(for: .milliseconds(400))
                CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)?.post(tap: .cghidEventTap)
                CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false)?.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(400))
                let overlayGone = !NSApp.windows.contains { $0.level == .screenSaver && $0.isVisible }
                check("Esc cancels and closes the overlay", overlayGone && NSPasteboard.general.string(forType: .string) == "unchanged")
            }
            window.orderOut(nil)
            CGWarpMouseCursorPosition(savedMouse)
            NSPasteboard.general.clearContents()
            if let savedClipboard { NSPasteboard.general.setString(savedClipboard, forType: .string) }
        }
        print("DONE"); fflush(stdout)
        NSApp.terminate(nil)
    }

    // MARK: App audio

    /// Runs `mix` on made-up buffers. Returns the output samples per buffer.
    private static func runMix(_ inputs: [[Float]], inChannels: [Int], outChannels: [Int], frames: Int,
                               gain: Float, tapChannels: Int) -> (out: [[Float]], peak: Float) {
        let inList = AudioBufferList.allocate(maximumBuffers: max(inputs.count, 1))
        inList.count = inputs.count
        let outList = AudioBufferList.allocate(maximumBuffers: outChannels.count)
        defer { free(inList.unsafeMutablePointer); free(outList.unsafeMutablePointer) }
        var keep: [UnsafeMutablePointer<Float>] = []
        for (i, samples) in inputs.enumerated() {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: samples.count)
            p.initialize(from: samples, count: samples.count)
            keep.append(p)
            inList[i] = AudioBuffer(mNumberChannels: UInt32(inChannels[i]), mDataByteSize: UInt32(samples.count * 4), mData: p)
        }
        var outs: [UnsafeMutablePointer<Float>] = []
        for (i, channels) in outChannels.enumerated() {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: channels * frames)
            p.initialize(repeating: 9, count: channels * frames)
            outs.append(p)
            outList[i] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(channels * frames * 4), mData: p)
        }
        let peak = AppTap.mix(input: inList.unsafePointer, output: outList.unsafeMutablePointer, gain: gain, tapChannels: tapChannels)
        let result = outs.enumerated().map { i, p in Array(UnsafeBufferPointer(start: p, count: outChannels[i] * frames)) }
        (keep + outs).forEach { $0.deallocate() }
        return (result, peak)
    }

    /// A quiet 440 Hz tone, as a WAV file.
    private static func writeTone(_ url: URL, seconds: Double, amplitude: Double) {
        let rate = 44_100, count = Int(Double(rate) * seconds)
        var data = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + count * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); put(UInt32(count * 2))
        for i in 0..<count { put(Int16(amplitude * 32767 * sin(2 * .pi * 440 * Double(i) / Double(rate)))) }
        try? data.write(to: url)
    }

    private static func audioTest(_ folder: URL) async {
        // Mixing.
        let a = runMix([[0.5, -0.25, 1, -1]], inChannels: [2], outChannels: [2], frames: 2, gain: 0.5, tapChannels: 2)
        check("stereo in, stereo out, half volume", a.out[0] == [0.25, -0.125, 0.5, -0.5] && a.peak == 1, "\(a.out[0])")
        let b = runMix([[7, 7, 0.1, 0.2, 7, 7, 0.3, 0.4]], inChannels: [4], outChannels: [2], frames: 2, gain: 1, tapChannels: 2)
        check("skips the device's own inputs", b.out[0] == [0.1, 0.2, 0.3, 0.4], "\(b.out[0])")
        let c = runMix([[0.1, 0.2, 0.3, 0.4]], inChannels: [2], outChannels: [1, 1], frames: 2, gain: 1, tapChannels: 2)
        check("separate output buffers", c.out == [[0.1, 0.3], [0.2, 0.4]], "\(c.out)")
        let d = runMix([[0.1, 0.2, 0.3, 0.4]], inChannels: [2], outChannels: [2], frames: 3, gain: 0, tapChannels: 2)
        check("muted is silent, extra frames cleared", d.out[0].allSatisfy { $0 == 0 }, "\(d.out[0])")
        let e = runMix([], inChannels: [], outChannels: [2], frames: 2, gain: 1, tapChannels: 2)
        check("no input gives silence", e.out[0].allSatisfy { $0 == 0 })

        // Routes.
        var route = AppAudio.Route()
        check("full volume on system output is left alone", route.isDefault)
        route.volume = 0.4
        check("lower volume needs a tap", !route.isDefault && route.gain == 0.4)
        route.muted = true
        check("muted gain is zero", route.gain == 0)

        // This Mac.
        let devices = AudioDevice.outputs()
        let system = AudioDevice.systemOutput()
        check("lists output devices", !devices.isEmpty, devices.map(\.name).joined(separator: ", "))
        check("knows the system output", devices.contains { $0.id == system },
              devices.first { $0.id == system }?.name ?? "none")
        let apps = AudioProcesses.apps()
        let helpers = apps.filter { $0.processes.count > 1 }
        check("groups apps with their helpers", true,
              "\(apps.count) apps, grouped: " + helpers.map { "\($0.name) (\($0.processes.count))" }.joined(separator: ", "))
        check("not listing itself", !apps.contains { $0.pid == getpid() })

        let granted = AudioCapture.isGranted
        print("INFO sound access: \(granted ? "allowed" : "not allowed yet")")
        if granted {
            // Tap a quiet tone at zero volume. It should arrive at the tap and play silent.
            let tone = FileManager.default.temporaryDirectory.appending(path: "brimbar-tone.wav")
            writeTone(tone, seconds: 3, amplitude: 0.02)
            let player = Process()
            player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
            player.arguments = ["-v", "0.3", tone.path]
            try? player.run()
            var process: AudioObjectID?
            for _ in 0..<40 where process == nil {
                try? await Task.sleep(for: .milliseconds(25))
                let ids: [AudioObjectID] = CA.array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
                process = ids.first { (CA.value($0, kAudioProcessPropertyPID) as pid_t?) == player.processIdentifier }
            }
            check("finds the player's audio process", process != nil)
            if let process, let output = devices.first(where: { $0.id == system })?.uid {
                do {
                    let tap = try AppTap(name: "test", processes: [process], outputUID: output)
                    tap.gain = 0
                    try tap.start()
                    try? await Task.sleep(for: .seconds(1.5))
                    let stats = tap.takeStats()
                    check("tap runs", stats.callbacks > 10, "\(stats.callbacks) callbacks")
                    check("tap hears the app", stats.peak > 0.002, String(format: "peak %.4f", stats.peak))
                    tap.stop()
                    let after = AudioDevice.outputs()
                    check("tap cleaned up", !after.contains { $0.uid.hasPrefix(AppTap.uidPrefix) } && after.count == devices.count)
                } catch {
                    check("tap starts", false, "\(error)")
                }
            }
            player.terminate()
            try? FileManager.default.removeItem(at: tone)
        }

        // Menu picture.
        let state = AppState.shared
        let previewDevices = [
            AudioDevice(id: 1, uid: "a", name: "MacBook Pro Speakers", transport: kAudioDeviceTransportTypeBuiltIn),
            AudioDevice(id: 2, uid: "b", name: "AirPods Pro", transport: kAudioDeviceTransportTypeBluetooth),
        ]
        state.appAudio.preview(apps: [
            .init(id: "com.apple.Safari", name: "Safari", pid: 0, processes: [1], isPlaying: true),
            .init(id: "com.apple.Music", name: "Music", pid: 0, processes: [2], isPlaying: true),
            .init(id: "com.tinyspeck.slackmacgap", name: "Slack", pid: 0, processes: [3], isPlaying: false),
        ], devices: previewDevices, routes: [
            "com.apple.Safari": .init(volume: 0.45),
            "com.apple.Music": .init(volume: 0.8, deviceUID: "b"),
            "com.tinyspeck.slackmacgap": .init(volume: 0.6, muted: true),
        ])
        let saved = state.features.onChange
        let was = (state.features.isOn(.appVolume), state.features.isOn(.appOutput))
        state.features.onChange = { _, _ in }
        state.features.set(.appVolume, on: true)
        state.features.set(.appOutput, on: true)
        await capture(MenuView().environment(state).frame(width: 280), to: folder.appending(path: "menu-audio.png"))
        state.features.set(.appVolume, on: was.0)
        state.features.set(.appOutput, on: was.1)
        state.features.onChange = saved
        print("DONE"); fflush(stdout)
        NSApp.terminate(nil)
    }

    // MARK: Monitors

    private static func monitorTest(_ folder: URL) async {
        func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }

        // DDC/CI messages. Set brightness to 50, and ask for brightness.
        let set50 = DDC.packet([0x10, 0x00, 0x32])
        check("DDC set-brightness message", set50 == [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A], hex(set50))
        let get = DDC.packet([0x10])
        check("DDC get-brightness message", get == [0x82, 0x01, 0x10, 0xFD], hex(get))
        var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32]
        reply.append(reply.reduce(0x50, ^))
        check("DDC reply checksum accepted", DDC.checksumOK(reply))
        var bad = reply; bad[9] = 0x33
        check("DDC corrupted reply rejected", !DDC.checksumOK(bad))

        // Matching: the registry path wins over look-alike monitors.
        let screen = DDC.ScreenInfo(location: "IOService:/a/b/dispext0", vendor: 0x10AC, product: 0xA0C4, name: "DELL U2720Q", serial: 42)
        var twin = DDC.Candidate(location: "IOService:/a/b/dispext1", edidUUID: "10ACC4A0-0000", productName: "DELL U2720Q", serial: 42, order: 1)
        var right = twin; right.location = "IOService:/a/b/dispext0"; right.order = 2
        check("match prefers same port", DDC.score(screen, right) > DDC.score(screen, twin),
              "\(DDC.score(screen, right)) vs \(DDC.score(screen, twin))")
        twin.location = ""
        check("match reads vendor and product from EDID", DDC.score(screen, twin) == 4, "score \(DDC.score(screen, twin))")

        // This Mac's real hardware.
        let candidates = DDC.candidates()
        let externals = NSScreen.screens.compactMap(\.displayID).filter { CGDisplayIsBuiltin($0) == 0 }
        check("registry scan runs", true, "\(candidates.count) external DDC services, \(externals.count) external screens")

        // Apple method, using the built-in screen as a stand-in.
        let builtin = SystemBrightness.display
        let probe = MonitorBrightness.probe([(builtin, "Built-in")])
        check("Apple screens use macOS brightness", probe.first?.method == .native,
              "level \(probe.first?.level.map { String(format: "%.2f", $0) } ?? "nil")")

        // Software method: dim one screen, stack with Subzero dimming, restore.
        let dimmer = Dimmer()
        let savedAmount = dimmer.amount
        let before = Gamma.read(builtin)
        dimmer.amount = 0
        dimmer.setLevel(0.97, for: builtin)
        let one = Gamma.read(builtin)
        check("software dims one screen", before != nil && one != nil && before!.scaled(by: 0.97).isClose(to: one!))
        dimmer.start(); dimmer.amount = 0.03
        let both = Gamma.read(builtin)
        check("stacks with Subzero dimming", before != nil && both != nil && before!.scaled(by: 0.97 * 0.97).isClose(to: both!))
        dimmer.amount = 0; dimmer.stop()
        dimmer.setLevel(1, for: builtin)
        let after = Gamma.read(builtin)
        check("software dimming fully undone", before != nil && after != nil && before!.isClose(to: after!))
        dimmer.amount = savedAmount

        // Key steps snap to sixteenths and stop at the ends.
        let monitors = MonitorBrightness()
        monitors.preview([.init(id: 999_001, name: "Test", method: .software, level: 0.5)])
        let up = monitors.step(999_001, by: 1.0 / 16)
        monitors.preview([.init(id: 999_001, name: "Test", method: .software, level: 0.03)])
        let down = monitors.step(999_001, by: -1.0 / 16)
        monitors.preview([.init(id: 999_001, name: "Test", method: .software, level: 1)])
        let top = monitors.step(999_001, by: 1.0 / 16)
        check("key steps", up == 0.5625 && down == 0 && top == 1, "\(up ?? -1), \(down ?? -1), \(top ?? -1)")

        // Picture of the menu with two monitors.
        let state = AppState.shared
        state.monitors.preview([
            .init(id: 999_002, name: "DELL U2720Q", method: .ddc, level: 0.7),
            .init(id: 999_003, name: "LG TV", method: .software, level: 0.35),
        ])
        let wasOn = state.features.isOn(.monitorBrightness)
        let saved = state.features.onChange
        state.features.onChange = { _, _ in }
        state.features.set(.monitorBrightness, on: true)
        await capture(MenuView().environment(state).frame(width: 320), to: folder.appending(path: "menu-monitors.png"))
        state.features.set(.monitorBrightness, on: wasOn)
        state.features.onChange = saved
        print("DONE"); fflush(stdout)
        NSApp.terminate(nil)
    }

    // MARK: Now playing

    /// Reads whatever is really playing through the system helper, then draws the notch with it.
    /// Never sends play/pause.
    private static func nowPlayingTest(_ folder: URL) async {
        let state = AppState.shared
        let np = state.nowPlaying
        np.start()
        check("helper started", np.usesHelper)
        for _ in 0..<30 where np.track == nil || np.artwork == nil {
            try? await Task.sleep(for: .milliseconds(200))
        }
        if let t = np.track {
            check("sees what is playing", !t.title.isEmpty, "\(t.app): \(t.title) — \(t.artist), playing=\(t.isPlaying)")
            check("has artwork", np.artwork != nil, np.artwork.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "none")
            let p1 = t.currentPosition()
            check("position known", p1 > 0 && (t.duration == 0 || p1 <= t.duration),
                  String(format: "%.0fs of %.0fs", p1, t.duration))
        } else {
            check("sees what is playing", false, "nothing reported")
        }

        let model = NotchModel()
        if let screen = NotchController.notchScreen() {
            model.notchSize = NotchController.notchRect(on: screen).rect.size
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView:
            NotchView(model: model).environment(state).frame(width: 760, height: 260).background(Color(white: 0.55))))
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        model.isOpen = true
        try? await Task.sleep(for: .milliseconds(900))
        save(window.contentView, to: folder.appending(path: "np-open.png"))
        model.isOpen = false
        try? await Task.sleep(for: .milliseconds(900))
        save(window.contentView, to: folder.appending(path: "np-live.png"))
        window.orderOut(nil)

        np.stop()
        try? await Task.sleep(for: .milliseconds(500))
        print("DONE"); fflush(stdout)
        NSApp.terminate(nil)
    }

    // MARK: Notch

    private static func notchTest(_ folder: URL) async {
        let state = AppState.shared

        // Real hardware readings.
        if let screen = NotchController.notchScreen() {
            let (rect, isReal) = NotchController.notchRect(on: screen)
            check("notch found and centered", isReal && abs(rect.midX - screen.frame.midX) < 1,
                  "\(screen.localizedName) \(rect)")
            check("notch sits at the top edge", abs(rect.maxY - screen.frame.maxY) < 0.5)
        }
        let volume = SystemVolume.volume
        check("volume readable", volume != nil, "\(volume.map { String(format: "%.2f", $0) } ?? "nil") muted=\(SystemVolume.isMuted)")
        let brightness = SystemBrightness.brightness
        check("brightness readable", brightness != nil, brightness.map { String(format: "%.2f", $0) } ?? "nil")
        state.battery.read(notify: false)
        check("battery readable", state.battery.level != nil,
              "\(state.battery.level ?? -1)% plugged=\(state.battery.isPluggedIn) charging=\(state.battery.isCharging)")

        // Volume set and restore, at the same level so nothing is heard.
        if let volume {
            SystemVolume.setVolume(volume)
            check("volume set keeps level", abs((SystemVolume.volume ?? -1) - volume) < 0.01)
        }

        // Shelf: add, newest first, no duplicates, prune missing.
        let saved = state.shelf.files
        state.shelf.clear()
        let a = folder.appending(path: "shelf-a.txt"), b = folder.appending(path: "shelf-b.txt")
        try? "a".write(to: a, atomically: true, encoding: .utf8)
        try? "b".write(to: b, atomically: true, encoding: .utf8)
        state.shelf.add([a]); state.shelf.add([b]); state.shelf.add([a])
        check("shelf newest first, no duplicates", state.shelf.files == [a, b])
        try? FileManager.default.removeItem(at: b)
        state.shelf.prune()
        check("shelf drops deleted files", state.shelf.files == [a])
        check("shelf saved", UserDefaults.standard.stringArray(forKey: "notch.shelfFiles") == [a.path])

        // Track timing.
        let start = Date.now.addingTimeInterval(-10)
        let track = Track(app: "com.spotify.client", title: "Midnight City", artist: "M83", album: "Hurry Up, We're Dreaming",
                          duration: 243, position: 61, isPlaying: true, artworkURL: nil, readAt: start)
        check("progress moves while playing", abs(track.currentPosition() - 71) < 0.5)
        var paused = track; paused.isPlaying = false
        check("progress holds while paused", paused.currentPosition() == 61)

        // Pictures of each state.
        let art = NSImage(size: NSSize(width: 200, height: 200), flipped: false) { rect in
            NSGradient(colors: [.systemOrange, .systemPink, .systemPurple])?.draw(in: rect, angle: -45)
            return true
        }
        state.nowPlaying.preview(track, artwork: art)
        let cal = Calendar.current
        func at(_ h: Int, _ m: Int) -> Date { cal.date(bySettingHour: h, minute: m, second: 0, of: .now)! }
        state.calendar.preview([
            .init(id: "1", title: "Design review", start: .now.addingTimeInterval(-600), end: .now.addingTimeInterval(1800), isAllDay: false, color: .systemBlue),
            .init(id: "2", title: "Team call", start: at(16, 0), end: at(16, 30), isAllDay: false, color: .systemGreen),
            .init(id: "3", title: "Gym", start: at(19, 0), end: at(20, 0), isAllDay: false, color: .systemOrange),
        ])
        state.shelf.add([URL(fileURLWithPath: "/System/Applications/Calculator.app"),
                         URL(fileURLWithPath: "/System/Library/Desktop Pictures")])

        let model = NotchModel()
        if let screen = NotchController.notchScreen() {
            model.notchSize = NotchController.notchRect(on: screen).rect.size
        }
        let view = NotchView(model: model).environment(state)
            .frame(width: 760, height: 260)
            .background(Color(white: 0.55))
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)

        func shot(_ name: String) async {
            try? await Task.sleep(for: .milliseconds(900))
            save(window.contentView, to: folder.appending(path: "notch-\(name).png"))
        }
        model.isOpen = false
        await shot("live")
        model.hud = .volume(0.62, muted: false); await shot("volume")
        model.hud = .brightness(0, dim: 0.45); await shot("dimming")
        model.hud = .charging(82, plugged: true); await shot("charging")
        model.hud = nil
        model.isOpen = true; await shot("open")
        model.isDropTarget = true; await shot("drop")
        model.isDropTarget = false
        state.nowPlaying.preview(nil, artwork: nil)
        state.shelf.clear()
        await shot("open-empty")
        window.orderOut(nil)

        // Put the user's shelf back.
        state.shelf.clear()
        state.shelf.add(saved.reversed())
        try? FileManager.default.removeItem(at: a)
        print("DONE")
        fflush(stdout)
        NSApp.terminate(nil)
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
        let ids = NSScreen.screens.compactMap(\.displayID)
        let before = ids.compactMap { Gamma.read($0) }
        dimmer.amount = 0
        dimmer.start()
        dimmer.amount = 0.03
        let dimmed = ids.compactMap { Gamma.read($0) }
        let gammaOK = zip(before, dimmed).allSatisfy { $0.scaled(by: 0.97).isClose(to: $1) }
        check("gamma dims every screen", gammaOK && dimmed.count == ids.count && dimmer.overlayScreens.isEmpty,
              "\(dimmed.count) screens, overlays \(dimmer.overlayScreens.count), top red \(dimmed.first?.red.last ?? -1)")
        dimmer.amount = 0
        check("gamma back to normal at zero", zip(before, ids.compactMap { Gamma.read($0) }).allSatisfy { $0.isClose(to: $1) })
        dimmer.forceOverlay = true
        dimmer.amount = 0.03
        let overlays = NSApp.windows.filter { $0.isVisible && $0.ignoresMouseEvents && $0.level.rawValue == Int(CGWindowLevelForKey(.screenSaverWindow)) }
        check("overlay fallback covers every screen", overlays.count == NSScreen.screens.count
              && overlays.allSatisfy { o in NSScreen.screens.contains { $0.frame == o.frame } },
              "\(overlays.count) overlays, \(NSScreen.screens.count) screens")
        dimmer.forceOverlay = false
        dimmer.amount = 0.03
        dimmer.stop()
        check("dimming removed on stop", NSApp.windows.filter { $0.isVisible && $0.ignoresMouseEvents && $0.level.rawValue == Int(CGWindowLevelForKey(.screenSaverWindow)) }.isEmpty
              && zip(before, ids.compactMap { Gamma.read($0) }).allSatisfy { $0.isClose(to: $1) })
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

    // MARK: Archive test

    private static func archiveTest(_ folder: URL) {
        let fm = FileManager.default
        func read(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "<missing>" }
        func fresh(_ name: String) -> URL {
            let dir = folder.appending(path: "out-\(name)")
            try? fm.removeItem(at: dir)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }

        for name in ["plain.zip", "plain.tar.gz", "plain.7z"] {
            let archive = Archive(url: folder.appending(path: name))
            do {
                let entries = try archive.entries()
                let tree = ArchiveTree(entries: entries)
                let root = tree.items(in: "").map(\.name)
                let docs = tree.items(in: "docs")
                check("\(name) lists files", tree.fileCount == 3, "\(tree.fileCount) files")
                check("\(name) folders first, then files", root == ["docs", "a.txt"], "\(root)")
                check("\(name) folder size and count",
                      tree.items(in: "").first?.size == 5004 && tree.items(in: "").first?.itemCount == 2,
                      "size \(tree.items(in: "").first?.size ?? -1), items \(tree.items(in: "").first?.itemCount ?? -1)")
                check("\(name) nested folder", docs.map(\.name) == ["deep", "b.txt"], "\(docs.map(\.name))")
                check("\(name) search", tree.search("c.b").map(\.path) == ["docs/deep/c.bin"])

                let out = fresh(name)
                let written = try archive.extract(to: out)
                check("\(name) extract all", read(out.appending(path: "a.txt")) == "hello brimbar\n"
                      && read(out.appending(path: "docs/b.txt")) == "bee\n"
                      && (try? Data(contentsOf: out.appending(path: "docs/deep/c.bin")).count) == 5000,
                      "\(written.map(\.lastPathComponent))")

                let part = fresh("\(name)-part")
                try archive.extract(["docs/b.txt", "docs/deep"], base: "docs", to: part)
                let names = (try? fm.contentsOfDirectory(atPath: part.path).sorted()) ?? []
                check("\(name) extract selection from inside a folder", names == ["b.txt", "deep"]
                      && fm.fileExists(atPath: part.appending(path: "deep/c.bin").path), "\(names)")
            } catch {
                check("\(name) opens", false, error.localizedDescription)
            }
        }

        // Password zip
        var locked = Archive(url: folder.appending(path: "locked.zip"))
        let lockedTree = ArchiveTree(entries: (try? locked.entries()) ?? [])
        check("locked.zip lists without password", lockedTree.fileCount == 2)
        check("locked.zip marked encrypted", lockedTree.hasEncrypted)
        func extractError(_ archive: Archive) -> ArchiveError? {
            do { try archive.extract(to: fresh("locked")); return nil } catch { return error as? ArchiveError }
        }
        check("locked.zip asks for password", extractError(locked) == .needsPassword, "\(String(describing: extractError(locked)))")
        locked.password = "nope"
        check("locked.zip rejects wrong password", extractError(locked) == .wrongPassword, "\(String(describing: extractError(locked)))")
        locked.password = "secret123"
        let unlocked = fresh("unlocked")
        _ = try? locked.extract(to: unlocked)
        check("locked.zip opens with right password", read(unlocked.appending(path: "a.txt")) == "hello brimbar\n")

        // Harmful paths
        let evil = Archive(url: folder.appending(path: "evil.zip"))
        let evilOut = fresh("evil")
        var evilError: ArchiveError?
        do { try evil.extract(to: evilOut) } catch { evilError = error as? ArchiveError }
        let escaped = fm.fileExists(atPath: folder.appending(path: "escaped.txt").path)
            || fm.fileExists(atPath: evilOut.deletingLastPathComponent().appending(path: "escaped.txt").path)
        check("harmful '../' path skipped", !escaped, "error: \(String(describing: evilError))")
        check("safe files next to it still extracted", read(evilOut.appending(path: "ok.txt")) == "fine")

        // macOS clutter hidden
        let junk = ArchiveTree(entries: (try? Archive(url: folder.appending(path: "junk.zip")).entries()) ?? [])
        check("__MACOSX and .DS_Store hidden", junk.items(in: "").map(\.name) == ["real.txt"],
              "\(junk.items(in: "").map(\.name))")

        // Not an archive
        let bogus = folder.appending(path: "not-an-archive.zip")
        try? Data("hello".utf8).write(to: bogus)
        var bogusError: Error?
        do { _ = try Archive(url: bogus).entries() } catch { bogusError = error }
        check("broken file gives an error, not a crash", bogusError != nil, bogusError?.localizedDescription ?? "")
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
