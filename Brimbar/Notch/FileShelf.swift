import AppKit
import UniformTypeIdentifiers

/// Files parked on the notch. Keeps links to the files, not copies. Saved between launches.
@Observable
final class FileShelf {
    private static let key = "notch.shelfFiles"
    static let limit = 30

    private(set) var files: [URL]

    init() {
        let paths = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
        files = paths.map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func add(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            files.removeAll { $0 == url }
            files.insert(url, at: 0)
        }
        if files.count > Self.limit { files.removeLast(files.count - Self.limit) }
        save()
    }

    func remove(_ url: URL) {
        files.removeAll { $0 == url }
        save()
    }

    func clear() {
        files.removeAll()
        save()
    }

    /// Drops files that were moved or deleted since they were added.
    func prune() {
        let before = files.count
        files.removeAll { !FileManager.default.fileExists(atPath: $0.path) }
        if files.count != before { save() }
    }

    func airDrop() {
        guard !files.isEmpty else { return }
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: files)
    }

    /// Reads file URLs out of a drop.
    func accept(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in self.add([url]) }
            }
        }
        return true
    }

    private func save() {
        UserDefaults.standard.set(files.map(\.path), forKey: Self.key)
    }
}
