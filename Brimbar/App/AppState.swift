import Foundation
import ApplicationServices

@Observable
final class AppState {
    static let shared = AppState()

    let features = FeatureStore()
    let launchAtLogin = LaunchAtLogin()
    let shortcuts = ShortcutStore()

    let clipboard = ClipboardHistory()
    let dimmer = Dimmer()
    let scroll = ScrollDirection()
    let dragSnapper = DragSnapper()

    let monitors = MonitorBrightness()
    let keyboardLight = KeyboardLight()
    let launcher = Launcher()
    let appAudio = AppAudio()
    let notchSettings = NotchSettings()
    let nowPlaying = NowPlaying()
    let shelf = FileShelf()
    let calendar = TodayCalendar()
    let battery = Battery()
    @ObservationIgnored let notch = NotchController()
    @ObservationIgnored private let mediaKeys = MediaKeys()
    /// False when the notch wants the volume keys but macOS refused (no Accessibility).
    private(set) var mediaKeysActive = false

    #if DEBUG
    func previewMediaKeys(_ on: Bool) { mediaKeysActive = on }
    #endif
    @ObservationIgnored private let keepAwake = KeepAwake()
    @ObservationIgnored private let cutPaste = FinderCutPaste()

    private init() {}

    func start() {
        shortcuts.onAction = { [weak self] action in self?.perform(action) }
        shortcuts.isActive = { [weak self] action in
            guard let feature = action.feature else { return true }
            return self?.features.isOn(feature) ?? false
        }
        shortcuts.registerAll()

        monitors.dimmer = dimmer
        notchSettings.onChange = { [weak self] in self?.applyNotch() }
        battery.onPlugChange = { [weak self] battery in
            guard let self, self.notchSettings.battery, let level = battery.level else { return }
            self.notch.showHUD(.charging(level, plugged: battery.isPluggedIn))
        }
        features.onChange = { [weak self] feature, on in self?.apply(feature, on: on) }
        // Start the brightness and volume key catcher as soon as Accessibility is allowed.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.mediaKeysActive, self.wantsMediaKeys, AXIsProcessTrusted() else { return }
                self.applyNotch()
            }
        }
        for feature in features.enabled {
            apply(feature, on: true)
        }
    }

    /// Runs a shortcut's action. The launcher calls this too.
    func perform(_ action: ShortcutAction) {
        if let position = action.snapPosition {
            WindowMover.snapFocused(to: position)
            return
        }
        switch action {
        case .openSettings: SettingsWindow.shared.show()
        case .clipboardHistory: ClipboardPanel.shared.toggle()
        case .plainTextPaste: PlainTextPaste.run()
        case .newFileInFinder: NewFileInFinder.run()
        case .screenText: ScreenText.run()
        case .launcher: LauncherPanel.shared.toggle()
        case .keyboardLightUp, .keyboardLightDown:
            let level = keyboardLight.step(up: action == .keyboardLightUp)
            notch.showHUD(.keyboard(Float(level)))
        default: break
        }
    }

    /// Starts or stops a feature's work when its switch flips.
    private func apply(_ feature: Feature, on: Bool) {
        if on && feature.needsAccessibility && !Permission.accessibility.isGranted {
            SettingsWindow.shared.show(tab: .permissions)
        }
        if on && feature == .screenText && !Permission.screenRecording.isGranted {
            Permission.screenRecording.request()
        }
        if on && feature == .newFileInFinder && !Permission.finderAutomation.isGranted {
            Permission.finderAutomation.request()
        }

        switch feature {
        case .clipboardHistory:
            on ? clipboard.start() : clipboard.stop()
        case .subzeroDimming:
            on ? dimmer.start() : dimmer.stop()
            applyNotch() // F1/F2 past zero and its popup.
        case .keepAwake:
            on ? keepAwake.start() : keepAwake.stop()
        case .windowSnapping:
            on ? dragSnapper.start() : dragSnapper.stop()
        case .scrollDirection:
            if !on {
                scroll.stop()
            } else if !scroll.start() {
                features.set(.scrollDirection, on: false) // No permission yet.
            }
        case .archiveBrowsing:
            QuickLookExtension.setEnabled(on)
        case .notch:
            applyNotch()
        case .appVolume, .appOutput:
            appAudio.set(volume: features.isOn(.appVolume), output: features.isOn(.appOutput))
            if on && !appAudio.canTap { appAudio.requestAccess() }
        case .launcher:
            if on { Task { await launcher.refreshApps() } } else { LauncherPanel.shared.close() }
        case .keyboardLight:
            on ? keyboardLight.start() : keyboardLight.stop()
            applyNotch() // Control + F1/F2 and the popup.
        case .monitorBrightness:
            on ? monitors.start() : monitors.stop()
            applyNotch() // F1/F2 on external screens.
        case .cutPasteFiles:
            if !on {
                cutPaste.stop()
            } else if !cutPaste.start() {
                features.set(.cutPasteFiles, on: false) // No permission yet.
            }
        default:
            break
        }

        // Claim or free this feature's shortcuts.
        shortcuts.registerAll()
    }

    private var wantsMediaKeys: Bool {
        (features.isOn(.notch) && notchSettings.mediaKeys) || features.isOn(.subzeroDimming)
            || features.isOn(.monitorBrightness) || features.isOn(.keyboardLight)
    }

    /// Starts each part of the notch that's switched on and stops the rest.
    /// Subzero dimming uses the notch popup and the key catcher too, even with the notch off.
    func applyNotch() {
        let on = features.isOn(.notch)
        let subzero = features.isOn(.subzeroDimming)
        let parts = notchSettings
        notch.opensOnHover = on
        // The notch's popup also shows brightness changes for dimming and monitors.
        on || subzero || features.isOn(.monitorBrightness) || features.isOn(.keyboardLight) ? notch.start() : notch.stop()
        on && parts.nowPlaying ? nowPlaying.start() : nowPlaying.stop()
        on && parts.calendar ? calendar.start() : calendar.stop()
        on && parts.battery ? battery.start() : battery.stop()
        if wantsMediaKeys {
            mediaKeysActive = mediaKeys.start()
        } else {
            mediaKeys.stop()
            mediaKeysActive = false
        }
    }
}
