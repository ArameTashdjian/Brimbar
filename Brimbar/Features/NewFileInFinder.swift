import AppKit
import Carbon.HIToolbox

/// Creates an empty "Untitled.txt" in the open Finder folder, selects it and starts renaming.
enum NewFileInFinder {
    static func run() {
        guard Permission.finderAutomation.isGranted else {
            Permission.finderAutomation.request()
            return
        }
        guard let folder = currentFolder() else { NSSound.beep(); return }

        let file = uniqueURL(in: folder, name: "Untitled", ext: "txt")
        guard FileManager.default.createFile(atPath: file.path, contents: Data()) else {
            NSSound.beep()
            return
        }
        select(file)
    }

    /// Finder's front window folder, or the Desktop if no window is open.
    static func currentFolder() -> URL? {
        let script = """
        tell application "Finder"
            try
                return POSIX path of (insertion location as alias)
            on error
                return POSIX path of (path to desktop folder)
            end try
        end tell
        """
        var error: NSDictionary?
        guard let path = NSAppleScript(source: script)?.executeAndReturnError(&error).stringValue else {
            NSLog("Brimbar: Finder folder lookup failed: \(String(describing: error))")
            return nil
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// "Untitled.txt", or "Untitled 2.txt" and up if taken.
    static func uniqueURL(in folder: URL, name: String, ext: String) -> URL {
        var url = folder.appending(path: "\(name).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(name) \(n).\(ext)")
            n += 1
        }
        return url
    }

    private static func select(_ file: URL) {
        let escaped = file.path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Finder"
            activate
            select (POSIX file "\(escaped)" as alias)
        end tell
        """
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)

        // Return starts renaming the selected file.
        guard Permission.accessibility.isGranted else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            Keyboard.press(CGKeyCode(kVK_Return))
        }
    }
}
