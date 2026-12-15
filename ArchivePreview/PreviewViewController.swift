import Cocoa
import QuickLookUI
import SwiftUI

/// Quick Look preview: press Space on an archive in Finder to see what's inside.
final class PreviewViewController: NSViewController, QLPreviewingController {
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 480))
    }

    func preparePreviewOfFile(at url: URL) async throws {
        let entries = try await Task.detached { try Archive(url: url).entries() }.value
        let host = NSHostingView(rootView: ArchivePreviewView(name: url.lastPathComponent, tree: ArchiveTree(entries: entries)))
        host.frame = view.bounds
        host.autoresizingMask = [.width, .height]
        view.subviews.forEach { $0.removeFromSuperview() }
        view.addSubview(host)
        preferredContentSize = NSSize(width: 520, height: 480)
    }
}
