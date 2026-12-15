import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// Opens archives in their own windows, one per file.
final class ArchiveBrowser: NSObject, NSWindowDelegate {
    static let shared = ArchiveBrowser()
    private var windows: [URL: NSWindow] = [:]

    func open(_ url: URL) {
        let url = url.standardizedFileURL
        if let window = windows[url] {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = ArchiveBrowserModel(url: url)
        let host = NSHostingController(rootView: ArchiveBrowserView(model: model))
        host.sceneBridgingOptions = [.toolbars, .title]

        let window = NSWindow(contentViewController: host)
        window.title = url.lastPathComponent
        window.representedURL = url
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 760, height: 500))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        windows[url] = window

        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        model.load()
    }

    func chooseAndOpen() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Archive.contentTypes
        panel.allowsMultipleSelection = true
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(open)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows = windows.filter { $0.value !== window }
    }
}

@Observable
final class ArchiveBrowserModel {
    enum Phase { case loading, ready, failed(String) }

    let url: URL
    private(set) var archive: Archive
    private(set) var tree = ArchiveTree(entries: [])
    private(set) var phase = Phase.loading
    private(set) var isWorking = false

    var folder = ""
    var query = ""
    var selection = Set<String>()
    var previewURL: URL?

    var askingPassword = false
    var passwordInput = ""
    var passwordError: String?
    @ObservationIgnored private var afterPassword: (() -> Void)?

    init(url: URL) {
        self.url = url
        self.archive = Archive(url: url)
    }

    var visibleNodes: [ArchiveNode] {
        query.isEmpty ? tree.items(in: folder) : tree.search(query)
    }

    /// Folder names from the top down to the current folder.
    var breadcrumbs: [(name: String, path: String)] {
        var crumbs = [(name: url.lastPathComponent, path: "")]
        var path = ""
        for part in folder.split(separator: "/") {
            path = path.isEmpty ? String(part) : path + "/" + part
            crumbs.append((String(part), path))
        }
        return crumbs
    }

    // MARK: Loading

    func load() {
        phase = .loading
        let archive = self.archive
        Task {
            do {
                let entries = try await Task.detached { try archive.entries() }.value
                tree = ArchiveTree(entries: entries)
                phase = .ready
            } catch ArchiveError.needsPassword, ArchiveError.wrongPassword {
                askForPassword { self.load() }
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Navigation

    func go(to path: String) {
        folder = path
        query = ""
        selection = []
    }

    func goUp() {
        go(to: ArchiveTree.parent(of: folder))
    }

    /// Double-click: enter folders, open files with their default app.
    func open(_ ids: Set<String>) {
        let nodes = visibleNodes.filter { ids.contains($0.id) }
        if nodes.count == 1, let node = nodes.first, node.isDirectory {
            go(to: node.path)
            return
        }
        withTemporaryCopy(of: nodes.filter { !$0.isDirectory }) { urls in
            urls.forEach { NSWorkspace.shared.open($0) }
        }
    }

    func quickLook() {
        guard let node = visibleNodes.first(where: { selection.contains($0.id) && !$0.isDirectory }) else { return }
        withTemporaryCopy(of: [node]) { [weak self] urls in self?.previewURL = urls.first }
    }

    // MARK: Extracting

    /// Extracts the selection (or everything) next to the archive, then shows it in Finder.
    func extract() {
        let parent = url.deletingLastPathComponent()
        let name = url.deletingPathExtension().lastPathComponent
        extract(to: uniqueFolder(in: parent, named: name))
    }

    func extractTo() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Extract"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        extract(to: folder)
    }

    private func extract(to destination: URL) {
        let ids = selection.isEmpty ? nil : selection
        let base = query.isEmpty && ids != nil ? folder : ""
        run { archive in
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            return try archive.extract(ids, base: base, to: destination)
        } then: { written in
            NSWorkspace.shared.activateFileViewerSelecting(written.isEmpty ? [destination] : written)
        }
    }

    private func withTemporaryCopy(of nodes: [ArchiveNode], then done: @escaping ([URL]) -> Void) {
        guard !nodes.isEmpty else { return }
        let paths = Set(nodes.map(\.path))
        let temp = FileManager.default.temporaryDirectory
            .appending(path: "Brimbar/\(UUID().uuidString)", directoryHint: .isDirectory)
        run({ archive in
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            try archive.extract(paths, base: "", to: temp)
            return paths.sorted().map { temp.appending(path: $0) }
        }, then: done)
    }

    /// Runs archive work off the main thread, asking for a password if needed.
    private func run(_ work: @escaping @Sendable (Archive) throws -> [URL], then done: @escaping ([URL]) -> Void) {
        if tree.hasEncrypted && (archive.password ?? "").isEmpty {
            askForPassword { [weak self] in self?.run(work, then: done) }
            return
        }
        isWorking = true
        let archive = self.archive
        Task {
            defer { isWorking = false }
            do {
                done(try await Task.detached { try work(archive) }.value)
            } catch ArchiveError.needsPassword, ArchiveError.wrongPassword {
                askForPassword { self.run(work, then: done) }
            } catch {
                let alert = NSAlert(error: error)
                alert.runModal()
            }
        }
    }

    // MARK: Password

    private func askForPassword(then action: @escaping () -> Void) {
        passwordError = archive.password == nil ? nil : "Wrong password. Try again."
        passwordInput = ""
        afterPassword = action
        askingPassword = true
    }

    func submitPassword() {
        archive.password = passwordInput
        askingPassword = false
        let action = afterPassword
        afterPassword = nil
        action?()
    }

    func cancelPassword() {
        askingPassword = false
        afterPassword = nil
        if case .loading = phase { phase = .failed(ArchiveError.needsPassword.localizedDescription) }
    }

    private func uniqueFolder(in parent: URL, named name: String) -> URL {
        var url = parent.appending(path: name, directoryHint: .isDirectory)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = parent.appending(path: "\(name) \(n)", directoryHint: .isDirectory)
            n += 1
        }
        return url
    }
}

struct ArchiveBrowserView: View {
    @Bindable var model: ArchiveBrowserModel

    var body: some View {
        content
            .frame(minWidth: 560, minHeight: 340)
            .toolbar { toolbar }
            .searchable(text: $model.query, placement: .toolbar, prompt: "Search archive")
            .quickLookPreview($model.previewURL)
            .sheet(isPresented: $model.askingPassword) { PasswordSheet(model: model) }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView("Can't open archive", systemImage: "archivebox", description: Text(message))
        case .ready:
            VStack(spacing: 0) {
                table
                Divider()
                statusBar
            }
        }
    }

    private var table: some View {
        Table(model.visibleNodes, selection: $model.selection) {
            TableColumn("Name") { node in
                Label {
                    Text(model.query.isEmpty ? node.name : node.path)
                        .lineLimit(1)
                } icon: {
                    Image(nsImage: FileIcons.icon(for: node))
                        .resizable()
                        .frame(width: 16, height: 16)
                }
            }
            TableColumn("Size") { node in
                Text(node.isDirectory ? "\(node.itemCount) items" : node.size.formatted(.byteCount(style: .file)))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .width(min: 70, ideal: 90, max: 120)
            TableColumn("Modified") { node in
                Text(node.modified.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "")
                    .foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 150, max: 200)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if !ids.isEmpty {
                Button("Open") { model.open(ids) }
                Button("Quick Look") { model.selection = ids; model.quickLook() }
                Divider()
                Button("Extract") { model.selection = ids; model.extract() }
                Button("Extract To…") { model.selection = ids; model.extractTo() }
            }
        } primaryAction: { ids in
            model.open(ids)
        }
        .onKeyPress(.space) {
            model.quickLook()
            return .handled
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if model.isWorking { ProgressView().controlSize(.small) }
            Text("\(model.tree.fileCount) files · \(model.tree.totalSize.formatted(.byteCount(style: .file)))")
            if model.tree.hasEncrypted { Image(systemName: "lock.fill") }
            Spacer()
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button("Back", systemImage: "chevron.left") { model.goUp() }
                .disabled(model.folder.isEmpty || !model.query.isEmpty)
        }
        ToolbarItem(placement: .navigation) {
            // Current folder; the archive name is already the window title.
            if !model.folder.isEmpty { breadcrumbMenu }
        }
        ToolbarItem(placement: .primaryAction) {
            Button(model.selection.isEmpty ? "Extract All" : "Extract", systemImage: "arrow.down.to.line") {
                model.extract()
            }
            .labelStyle(.titleAndIcon)
            .disabled(model.isWorking)
        }
    }

    private var breadcrumbMenu: some View {
            Menu {
                ForEach(model.breadcrumbs, id: \.path) { crumb in
                    Button(crumb.name) { model.go(to: crumb.path) }
                }
            } label: {
                Text(model.breadcrumbs.last?.name ?? "")
            }
            .menuIndicator(.hidden)
            .fixedSize()
    }
}

private struct PasswordSheet: View {
    @Bindable var model: ArchiveBrowserModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Password", systemImage: "lock.fill")
                .font(.headline)
            SecureField("Password", text: $model.passwordInput)
                .onSubmit(model.submitPassword)
            if let error = model.passwordError {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: model.cancelPassword)
                Button("Open", action: model.submitPassword)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
    }
}

/// Finder icons by file type, cached.
enum FileIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for node: ArchiveNode) -> NSImage {
        let ext = node.isDirectory ? "/" : (node.name as NSString).pathExtension.lowercased()
        if let icon = cache[ext] { return icon }
        let type = node.isDirectory ? UTType.folder : (UTType(filenameExtension: ext) ?? .data)
        let icon = NSWorkspace.shared.icon(for: type)
        cache[ext] = icon
        return icon
    }

    /// The real icon of a file on disk (thumbnails for apps, folders with custom icons, and so on).
    static func icon(for url: URL, size: CGFloat) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: size, height: size)
        return icon
    }
}
