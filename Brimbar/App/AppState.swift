import Foundation

@Observable
final class AppState {
    static let shared = AppState()

    let features = FeatureStore()
    let launchAtLogin = LaunchAtLogin()
    let shortcuts = ShortcutStore()

    let clipboard = ClipboardHistory()
    let dimmer = Dimmer()
    let scroll = ScrollDirection()
    @ObservationIgnored private let keepAwake = KeepAwake()

    private init() {}

    func start() {
        shortcuts.onAction = { [weak self] action in self?.handle(action) }
        shortcuts.registerAll()

        features.onChange = { [weak self] feature, on in self?.apply(feature, on: on) }
        for feature in features.enabled {
            apply(feature, on: true)
        }
    }

    private func handle(_ action: ShortcutAction) {
        switch action {
        case .openSettings:
            SettingsWindow.shared.show()
        case .clipboardHistory:
            if features.isOn(.clipboardHistory) { ClipboardPanel.shared.toggle() }
        case .plainTextPaste:
            if features.isOn(.plainTextPaste) { PlainTextPaste.run() }
        }
    }

    /// Starts or stops a feature's work when its switch flips.
    private func apply(_ feature: Feature, on: Bool) {
        if on && feature.needsAccessibility && !Permission.accessibility.isGranted {
            SettingsWindow.shared.show(tab: .permissions)
        }

        switch feature {
        case .clipboardHistory:
            on ? clipboard.start() : clipboard.stop()
        case .subzeroDimming:
            on ? dimmer.start() : dimmer.stop()
        case .keepAwake:
            on ? keepAwake.start() : keepAwake.stop()
        case .scrollDirection:
            if !on {
                scroll.stop()
            } else if !scroll.start() {
                // No permission yet: switch it back off.
                features.set(.scrollDirection, on: false)
            }
        default:
            break
        }
    }
}
