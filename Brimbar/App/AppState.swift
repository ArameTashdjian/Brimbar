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
    let dragSnapper = DragSnapper()
    @ObservationIgnored private let keepAwake = KeepAwake()
    @ObservationIgnored private let cutPaste = FinderCutPaste()

    private init() {}

    func start() {
        shortcuts.onAction = { [weak self] action in self?.handle(action) }
        shortcuts.isActive = { [weak self] action in
            guard let feature = action.feature else { return true }
            return self?.features.isOn(feature) ?? false
        }
        shortcuts.registerAll()

        features.onChange = { [weak self] feature, on in self?.apply(feature, on: on) }
        for feature in features.enabled {
            apply(feature, on: true)
        }
    }

    private func handle(_ action: ShortcutAction) {
        if let position = action.snapPosition {
            WindowMover.snapFocused(to: position)
            return
        }
        switch action {
        case .openSettings: SettingsWindow.shared.show()
        case .clipboardHistory: ClipboardPanel.shared.toggle()
        case .plainTextPaste: PlainTextPaste.run()
        case .newFileInFinder: NewFileInFinder.run()
        default: break
        }
    }

    /// Starts or stops a feature's work when its switch flips.
    private func apply(_ feature: Feature, on: Bool) {
        if on && feature.needsAccessibility && !Permission.accessibility.isGranted {
            SettingsWindow.shared.show(tab: .permissions)
        }
        if on && feature == .newFileInFinder && !Permission.finderAutomation.isGranted {
            Permission.finderAutomation.request()
        }

        switch feature {
        case .clipboardHistory:
            on ? clipboard.start() : clipboard.stop()
        case .subzeroDimming:
            on ? dimmer.start() : dimmer.stop()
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
}
