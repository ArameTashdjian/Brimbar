import Foundation

/// Turns the archive Quick Look preview on or off with macOS's plug-in tool.
enum QuickLookExtension {
    static let bundleID = "app.brimbar.Brimbar.ArchivePreview"

    static func setEnabled(_ on: Bool) {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        tool.arguments = ["-e", on ? "use" : "ignore", "-i", bundleID]
        try? tool.run()
    }
}
