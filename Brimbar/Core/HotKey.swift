import AppKit
import Carbon.HIToolbox

/// A global keyboard shortcut, stored with Carbon key code and modifiers.
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var display: String

    init(keyCode: UInt32, modifiers: UInt32, display: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.display = display
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        var text = ""
        if flags.contains(.control) { mods |= UInt32(controlKey); text += "⌃" }
        if flags.contains(.option) { mods |= UInt32(optionKey); text += "⌥" }
        if flags.contains(.shift) { mods |= UInt32(shiftKey); text += "⇧" }
        if flags.contains(.command) { mods |= UInt32(cmdKey); text += "⌘" }

        let code = UInt32(event.keyCode)
        let isFunctionKey = Self.functionKeys[code] != nil
        // Needs a real modifier, unless it's an F-key.
        guard mods & UInt32(cmdKey | optionKey | controlKey) != 0 || isFunctionKey else { return nil }

        keyCode = code
        modifiers = mods
        display = text + Self.keyName(code: code, event: event)
    }

    private static let functionKeys: [UInt32: String] = [
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
        UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
        UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
    ]

    private static let specialKeys: [UInt32: String] = [
        UInt32(kVK_Space): "Space", UInt32(kVK_Return): "↩", UInt32(kVK_Tab): "⇥",
        UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→",
        UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓",
    ]

    private static func keyName(code: UInt32, event: NSEvent) -> String {
        if let name = functionKeys[code] ?? specialKeys[code] { return name }
        return (event.charactersIgnoringModifiers ?? "?").uppercased()
    }
}

/// Registers system-wide shortcuts. No permission needed.
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var nextID: UInt32 = 1
    private var installed = false

    private init() {}

    func register(_ shortcut: Shortcut, handler: @escaping () -> Void) -> UInt32? {
        installIfNeeded()
        let id = nextID
        nextID += 1

        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4252_4D42), id: id) // "BRMB"
        let status = RegisterEventHotKey(
            shortcut.keyCode, shortcut.modifiers, hotKeyID,
            GetApplicationEventTarget(), 0, &ref
        )
        guard status == noErr, let ref else { return nil }
        refs[id] = ref
        handlers[id] = handler
        return id
    }

    func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        handlers[id] = nil
    }

    fileprivate func fire(_ id: UInt32) {
        handlers[id]?()
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotKeyCallback, 1, &spec, nil, nil)
    }
}

private nonisolated func hotKeyCallback(_: EventHandlerCallRef?, event: EventRef?, _: UnsafeMutableRawPointer?) -> OSStatus {
    var hotKeyID = EventHotKeyID()
    GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
        nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
    )
    let id = hotKeyID.id
    MainActor.assumeIsolated { HotKeyCenter.shared.fire(id) }
    return noErr
}

enum ShortcutAction: String, CaseIterable, Identifiable {
    case launcher
    case clipboardHistory
    case plainTextPaste
    case screenText
    case snapLeftHalf, snapRightHalf, snapTopHalf, snapBottomHalf
    case snapTopLeft, snapTopRight, snapBottomLeft, snapBottomRight
    case snapMaximize, snapCenter
    case newFileInFinder
    case keyboardLightUp, keyboardLightDown
    case openSettings

    var id: String { rawValue }

    var name: String {
        switch self {
        case .launcher: "Open launcher"
        case .clipboardHistory: "Clipboard history"
        case .plainTextPaste: "Paste as plain text"
        case .screenText: "Copy text from screen"
        case .snapLeftHalf: "Left half"
        case .snapRightHalf: "Right half"
        case .snapTopHalf: "Top half"
        case .snapBottomHalf: "Bottom half"
        case .snapTopLeft: "Top left"
        case .snapTopRight: "Top right"
        case .snapBottomLeft: "Bottom left"
        case .snapBottomRight: "Bottom right"
        case .snapMaximize: "Fill screen"
        case .snapCenter: "Center"
        case .newFileInFinder: "New file in Finder"
        case .keyboardLightUp: "Brighter"
        case .keyboardLightDown: "Dimmer"
        case .openSettings: "Open settings"
        }
    }

    /// The feature that must be on for this shortcut to be active.
    var feature: Feature? {
        switch self {
        case .launcher: .launcher
        case .clipboardHistory: .clipboardHistory
        case .plainTextPaste: .plainTextPaste
        case .screenText: .screenText
        case .newFileInFinder: .newFileInFinder
        case .keyboardLightUp, .keyboardLightDown: .keyboardLight
        case .openSettings: nil
        default: .windowSnapping
        }
    }

    var snapPosition: SnapPosition? {
        switch self {
        case .snapLeftHalf: .leftHalf
        case .snapRightHalf: .rightHalf
        case .snapTopHalf: .topHalf
        case .snapBottomHalf: .bottomHalf
        case .snapTopLeft: .topLeft
        case .snapTopRight: .topRight
        case .snapBottomLeft: .bottomLeft
        case .snapBottomRight: .bottomRight
        case .snapMaximize: .maximize
        case .snapCenter: .center
        default: nil
        }
    }

    var defaultShortcut: Shortcut? {
        let ctrlOpt = UInt32(controlKey | optionKey)
        func make(_ key: Int, _ mods: UInt32, _ text: String) -> Shortcut {
            Shortcut(keyCode: UInt32(key), modifiers: mods, display: text)
        }
        return switch self {
        // Spotlight's key. The menu offers to turn Spotlight's off, which macOS needs first.
        case .launcher: make(kVK_Space, UInt32(cmdKey), "⌘Space")
        case .clipboardHistory: make(kVK_ANSI_V, UInt32(controlKey | cmdKey), "⌃⌘V")
        case .plainTextPaste: make(kVK_ANSI_V, UInt32(controlKey | optionKey | cmdKey), "⌃⌥⌘V")
        case .screenText: make(kVK_ANSI_2, UInt32(shiftKey | cmdKey), "⇧⌘2")
        case .snapLeftHalf: make(kVK_LeftArrow, ctrlOpt, "⌃⌥←")
        case .snapRightHalf: make(kVK_RightArrow, ctrlOpt, "⌃⌥→")
        case .snapTopHalf: make(kVK_UpArrow, ctrlOpt, "⌃⌥↑")
        case .snapBottomHalf: make(kVK_DownArrow, ctrlOpt, "⌃⌥↓")
        case .snapTopLeft: make(kVK_ANSI_U, ctrlOpt, "⌃⌥U")
        case .snapTopRight: make(kVK_ANSI_I, ctrlOpt, "⌃⌥I")
        case .snapBottomLeft: make(kVK_ANSI_J, ctrlOpt, "⌃⌥J")
        case .snapBottomRight: make(kVK_ANSI_K, ctrlOpt, "⌃⌥K")
        case .snapMaximize: make(kVK_Return, ctrlOpt, "⌃⌥↩")
        case .snapCenter: make(kVK_ANSI_C, ctrlOpt, "⌃⌥C")
        case .newFileInFinder: make(kVK_ANSI_N, ctrlOpt, "⌃⌥N")
        case .keyboardLightUp, .keyboardLightDown, .openSettings: nil
        }
    }
}

@Observable
final class ShortcutStore {
    private(set) var shortcuts: [ShortcutAction: Shortcut] = [:]
    @ObservationIgnored var onAction: (ShortcutAction) -> Void = { _ in }
    /// Only shortcuts whose feature is on are claimed, so they don't block other apps.
    @ObservationIgnored var isActive: (ShortcutAction) -> Bool = { _ in true }
    @ObservationIgnored private var ids: [ShortcutAction: UInt32] = [:]

    init() {
        for action in ShortcutAction.allCases {
            // No saved value: use the default. Empty data: the user cleared it.
            guard let data = UserDefaults.standard.data(forKey: key(action)) else {
                shortcuts[action] = action.defaultShortcut
                continue
            }
            shortcuts[action] = try? JSONDecoder().decode(Shortcut.self, from: data)
        }
    }

    func set(_ shortcut: Shortcut?, for action: ShortcutAction) {
        shortcuts[action] = shortcut
        let data = shortcut.flatMap { try? JSONEncoder().encode($0) } ?? Data()
        UserDefaults.standard.set(data, forKey: key(action))
        register(action)
    }

    func registerAll() {
        ShortcutAction.allCases.forEach(register)
    }

    private func register(_ action: ShortcutAction) {
        if let id = ids.removeValue(forKey: action) { HotKeyCenter.shared.unregister(id) }
        guard let shortcut = shortcuts[action], isActive(action) else { return }
        ids[action] = HotKeyCenter.shared.register(shortcut) { [weak self] in
            self?.onAction(action)
        }
    }

    private func key(_ action: ShortcutAction) -> String { "shortcut.\(action.rawValue)" }

    #if DEBUG
    func isRegistered(_ action: ShortcutAction) -> Bool { ids[action] != nil }
    #endif
}
