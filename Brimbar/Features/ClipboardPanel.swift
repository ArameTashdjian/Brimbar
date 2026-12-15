import SwiftUI

/// A floating panel that takes typing without taking focus from the app you were in.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func resignKey() {
        super.resignKey()
        close()
    }
}

final class ClipboardPanel {
    static let shared = ClipboardPanel()
    private var panel: KeyPanel?

    private init() {}

    func toggle() {
        if panel?.isVisible == true { close() } else { show() }
    }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel

        let history = AppState.shared.clipboard
        panel.contentView = NSHostingView(rootView: ClipboardListView(
            history: history,
            onPick: { [weak self] item in
                self?.close()
                history.paste(item)
            },
            onClose: { [weak self] in self?.close() }
        ))

        // Open next to the mouse, kept inside the screen.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        var origin = NSPoint(x: mouse.x - 20, y: mouse.y - panel.frame.height + 10)
        if let visible = screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - panel.frame.width - 8)
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - panel.frame.height - 8)
        }
        panel.setFrameOrigin(origin)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> KeyPanel {
        let panel = KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 420),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        [.closeButton, .miniaturizeButton, .zoomButton].forEach {
            panel.standardWindowButton($0)?.isHidden = true
        }
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }
}

struct ClipboardListView: View {
    let history: ClipboardHistory
    let onPick: (ClipItem) -> Void
    let onClose: () -> Void

    @State private var query = ""
    @State private var selection = 0
    @FocusState private var searchFocused: Bool

    private var filtered: [ClipItem] {
        guard !query.isEmpty else { return history.items }
        return history.items.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($searchFocused)
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onKeyPress(.return) { pickSelected(); return .handled }
                    .onKeyPress(.escape) { onClose(); return .handled }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider()

            if filtered.isEmpty {
                ContentUnavailableView(
                    history.items.isEmpty ? "Nothing copied yet" : "No matches",
                    systemImage: "doc.on.clipboard"
                )
                .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, item in
                                ClipRow(item: item, isSelected: index == selection)
                                    .id(index)
                                    .onTapGesture { onPick(item) }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: selection) { _, new in proxy.scrollTo(new) }
                }
            }
        }
        .frame(width: 380, height: 420)
        .background(.regularMaterial)
        .onAppear { searchFocused = true }
        .onChange(of: query) { selection = 0 }
    }

    private func move(_ step: Int) {
        guard !filtered.isEmpty else { return }
        selection = min(max(selection + step, 0), filtered.count - 1)
    }

    private func pickSelected() {
        guard filtered.indices.contains(selection) else { return }
        onPick(filtered[selection])
    }
}

private struct ClipRow: View {
    let item: ClipItem
    let isSelected: Bool

    var body: some View {
        HStack {
            Text(item.text.trimmingCharacters(in: .whitespacesAndNewlines))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(item.date, format: .relative(presentation: .named))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color.accentColor.opacity(0.25) : .clear)
        )
        .contentShape(Rectangle())
    }
}
