import AppKit

/// Pastes the clipboard as plain text, then puts the original clipboard back.
enum PlainTextPaste {
    static func run() {
        guard Permission.accessibility.isGranted else {
            SettingsWindow.shared.show(tab: .permissions)
            return
        }
        let pasteboard = NSPasteboard.general
        guard let text = pasteboard.string(forType: .string) else {
            NSSound.beep()
            return
        }

        let saved = copyItems(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        Keyboard.pressPaste()

        Task {
            try? await Task.sleep(for: .milliseconds(400))
            pasteboard.clearContents()
            pasteboard.writeObjects(saved)
        }
    }

    private static func copyItems(_ pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }
}
