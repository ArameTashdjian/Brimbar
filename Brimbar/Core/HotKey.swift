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
    case clipboardHistory
    case plainTextPaste
    case openSettings

    var id: String { rawValue }

    var name: String {
        switch self {
        case .clipboardHistory: "Clipboard history"
        case .plainTextPaste: "Paste as plain text"
        case .openSettings: "Open settings"
        }
    }

    var defaultShortcut: Shortcut? {
        let v = UInt32(kVK_ANSI_V)
        return switch self {
        case .clipboardHistory: Shortcut(keyCode: v, modifiers: UInt32(controlKey | cmdKey), display: "⌃⌘V")
        case .plainTextPaste: Shortcut(keyCode: v, modifiers: UInt32(controlKey | optionKey | cmdKey), display: "⌃⌥⌘V")
        case .openSettings: nil
        }
    }
}

@Observable
final class ShortcutStore {
    private(set) var shortcuts: [ShortcutAction: Shortcut] = [:]
    @ObservationIgnored var onAction: (ShortcutAction) -> Void = { _ in }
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
        guard let shortcut = shortcuts[action] else { return }
        ids[action] = HotKeyCenter.shared.register(shortcut) { [weak self] in
            self?.onAction(action)
        }
    }

    private func key(_ action: ShortcutAction) -> String { "shortcut.\(action.rawValue)" }
}
