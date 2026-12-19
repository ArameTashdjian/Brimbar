import SwiftUI

/// The launcher's floating window. It doesn't take focus from the app you were in,
/// so window and paste actions act on that app.
final class LauncherPanel {
    static let shared = LauncherPanel()
    private var panel: KeyPanel?
    static let size = CGSize(width: 750, height: 474)
    static let barHeight: CGFloat = 64

    private init() {}

    var isVisible: Bool { panel?.isVisible == true }

    func toggle() {
        if isVisible { close() } else { show() }
    }

    func show(query: String = "") {
        let state = AppState.shared
        let panel = self.panel ?? makePanel()
        self.panel = panel
        Task { await state.launcher.refreshApps() }

        panel.contentView = NSHostingView(rootView: LauncherView(
            launcher: state.launcher,
            features: state.features,
            onRun: { [weak self] item in
                self?.close()
                state.launcher.run(item)
            },
            onAction: { [weak self] action in
                self?.close()
                action.run()
            },
            onClose: { [weak self] in self?.close() },
            onExpand: { [weak self] expanded in self?.setExpanded(expanded) },
            initialQuery: query
        ))

        // Centered, in the upper part of the screen the pointer is on.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            let top = area.maxY - area.height * 0.22
            let height = query.isEmpty ? Self.barHeight : Self.size.height
            panel.setFrame(NSRect(x: area.midX - Self.size.width / 2, y: top - height,
                                  width: Self.size.width, height: height), display: false)
        }
        panel.makeKeyAndOrderFront(nil)
        focusField()
    }

    /// Puts the cursor in the search field. SwiftUI's own focus doesn't always take
    /// in a panel that opens while Brimbar is in the background.
    private func focusField() {
        Task { @MainActor [weak self] in
            for _ in 0..<10 {
                guard let panel = self?.panel, panel.isVisible else { return }
                if panel.firstResponder is NSText { return } // A field editor: the field has focus.
                if let field = Self.findField(in: panel.contentView) { panel.makeFirstResponder(field) }
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    private static func findField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        for subview in view.subviews {
            if let field = findField(in: subview) { return field }
        }
        return nil
    }

    /// Just the search bar, or the bar with results under it. The bar stays put.
    private func setExpanded(_ expanded: Bool) {
        guard let panel else { return }
        let height = expanded ? Self.size.height : Self.barHeight
        guard abs(panel.frame.height - height) > 0.5 else { return }
        var frame = panel.frame
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    func close() {
        panel?.orderOut(nil)
    }

    #if DEBUG
    var windowNumber: Int? { panel?.windowNumber }
    #endif

    private func makePanel() -> KeyPanel {
        let panel = KeyPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }
}

struct LauncherView: View {
    let launcher: Launcher
    let features: FeatureStore
    let onRun: (LauncherItem) -> Void
    let onAction: (LauncherAction) -> Void
    let onClose: () -> Void
    let onExpand: (Bool) -> Void
    var initialQuery = ""

    @State private var query = ""
    @State private var selection = 0
    @State private var showActions = false
    @State private var actionSelection = 0
    @State private var running = Launcher.runningIDs()
    @FocusState private var focused: Bool

    static let corner: CGFloat = 24
    private static let footerHeight: CGFloat = 56

    var body: some View {
        let page = launcher.page(for: query, features: features)
        let items = page.items
        let selected = items.indices.contains(selection) ? items[selection] : nil
        let actions = selected.map { launcher.actions(for: $0) } ?? []
        let expanded = !query.trimmingCharacters(in: .whitespaces).isEmpty

        VStack(spacing: 0) {
            searchBar(items: items, selected: selected, actions: actions)

            if expanded {
                ZStack(alignment: .bottom) {
                    list(page: page, items: items)
                    // Rows fade out under the floating footer.
                    LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.footerHeight + 12)
                        .allowsHitTesting(false)
                    footer(selected: selected)
                    if showActions {
                        ActionMenu(actions: actions, selection: actionSelection) { onAction($0) }
                            .padding(.trailing, 12)
                            .padding(.bottom, Self.footerHeight)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(width: LauncherPanel.size.width,
               height: expanded ? LauncherPanel.size.height : LauncherPanel.barHeight, alignment: .top)
        .background {
            ZStack {
                BlurBehind()
                LinearGradient(colors: [.black.opacity(0.32), .black.opacity(0.18)], startPoint: .top, endPoint: .bottom)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
        // A dark edge with a faint light line inside it, like a glass rim.
        .overlay(RoundedRectangle(cornerRadius: Self.corner, style: .continuous).strokeBorder(.black.opacity(0.55), lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: Self.corner - 1, style: .continuous).strokeBorder(.white.opacity(0.09), lineWidth: 1).padding(1))
        .environment(\.colorScheme, .dark)
        .onAppear {
            query = initialQuery
            focused = true
        }
        .onChange(of: query) {
            selection = 0
            showActions = false
        }
        .onChange(of: selection) { showActions = false }
        .onChange(of: expanded) { _, new in onExpand(new) }
    }

    private func searchBar(items: [LauncherItem], selected: LauncherItem?, actions: [LauncherAction]) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.white.opacity(0.55))
            TextField("Search for apps and commands…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 19))
                .focused($focused)
        }
        .padding(.horizontal, 22)
        .frame(height: LauncherPanel.barHeight)
        .onKeyPress(.downArrow) {
            if showActions { actionSelection = min(actionSelection + 1, actions.count - 1) }
            else if !items.isEmpty { selection = min(selection + 1, items.count - 1) }
            return .handled
        }
        .onKeyPress(.upArrow) {
            if showActions { actionSelection = max(actionSelection - 1, 0) }
            else { selection = max(selection - 1, 0) }
            return .handled
        }
        .onKeyPress(.return) {
            if showActions, actions.indices.contains(actionSelection) { onAction(actions[actionSelection]) }
            else if let selected { onRun(selected) }
            return .handled
        }
        .onKeyPress(.escape) {
            if showActions { showActions = false }
            else if query.isEmpty { onClose() }
            else { query = "" }
            return .handled
        }
        .onKeyPress(keys: ["k"]) { press in
            guard press.modifiers.contains(.command), selected != nil else { return .ignored }
            actionSelection = 0
            showActions.toggle()
            return .handled
        }
    }

    private func list(page: Launcher.Page, items: [LauncherItem]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let calc = page.calculator {
                        SectionTitle("Calculator")
                        CalculatorCard(item: calc, isSelected: selection == 0)
                            .id(calc.id)
                            .onTapGesture { onRun(calc) }
                    }
                    ForEach(page.sections) { section in
                        SectionTitle(section.title)
                        ForEach(section.items) { item in
                            let index = items.firstIndex { $0.id == item.id } ?? 0
                            LauncherRow(item: item, isSelected: index == selection,
                                        isRunning: running.contains(String(item.id.dropFirst("app:".count))))
                                .id(item.id)
                                .contentShape(Rectangle())
                                .onTapGesture { onRun(item) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, Self.footerHeight + 8)
            }
            .scrollIndicators(.never)
            .onChange(of: selection) { _, new in
                guard items.indices.contains(new) else { return }
                proxy.scrollTo(items[new].id)
            }
        }
    }

    private func footer(selected: LauncherItem?) -> some View {
        HStack {
            Button { SettingsWindow.shared.show(); onClose() } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(.white.opacity(0.08)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.1)))
            }
            .buttonStyle(.plain)

            Spacer()

            if let selected {
                HStack(spacing: 10) {
                    Text(selected.kind.actionName)
                        .font(.system(size: 13, weight: .medium))
                    KeyCap("↩")
                    Rectangle().fill(.white.opacity(0.15)).frame(width: 1, height: 16).padding(.horizontal, 4)
                    Text("Actions")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                    HStack(spacing: 3) {
                        KeyCap("⌘")
                        KeyCap("K")
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 8)
                .frame(height: 38)
                .background(Capsule().fill(.white.opacity(0.08)))
                .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
                .contentShape(Capsule())
                .onTapGesture {
                    actionSelection = 0
                    showActions.toggle()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 9)
    }
}

private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.55))
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 8)
    }
}

private struct LauncherRow: View {
    let item: LauncherItem
    let isSelected: Bool
    let isRunning: Bool

    var body: some View {
        HStack(spacing: 12) {
            LauncherIcon(item: item, size: 22)
                .overlay(alignment: .bottom) {
                    if isRunning {
                        Circle().fill(.white.opacity(0.6)).frame(width: 3, height: 3).offset(y: 6)
                    }
                }
            Text(item.title)
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)
            if !item.subtitle.isEmpty {
                Text(item.subtitle)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(item.kind.label)
                .font(.system(size: 13.5))
                .foregroundStyle(.white.opacity(0.5))
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background(isSelected ? Color.white.opacity(0.11) : .clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct CalculatorCard: View {
    let item: LauncherItem
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 0) {
            Text(item.subtitle)
                .frame(maxWidth: .infinity)
            Image(systemName: "arrow.right")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
            Text(item.title)
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
        }
        .font(.system(size: 28))
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .padding(.horizontal, 16)
        .frame(height: 96)
        .background(Color.white.opacity(isSelected ? 0.11 : 0.05),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.bottom, 6)
    }
}

/// The ⌘K menu, above the footer on the right.
private struct ActionMenu: View {
    let actions: [LauncherAction]
    let selection: Int
    let onPick: (LauncherAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                HStack(spacing: 10) {
                    Image(systemName: action.isPrimary ? "arrow.up.forward.app" : action.symbol)
                        .font(.system(size: 13))
                        .frame(width: 18)
                        .foregroundStyle(action.isDestructive ? Color.red : .white.opacity(0.8))
                    Text(action.title)
                        .font(.system(size: 13.5))
                        .foregroundStyle(action.isDestructive ? Color.red : .white.opacity(0.95))
                    Spacer(minLength: 12)
                    if action.isPrimary { KeyCap("↩") }
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(index == selection ? Color.white.opacity(0.11) : .clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { onPick(action) }
            }
        }
        .padding(6)
        .frame(width: 300)
        .background {
            ZStack {
                BlurBehind()
                Color.black.opacity(0.4)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.4), radius: 16, y: 6)
    }
}

/// Outlined, like a key on the keyboard.
private struct KeyCap: View {
    let key: String
    init(_ key: String) { self.key = key }

    var body: some View {
        Text(key)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.75))
            .frame(minWidth: 22, minHeight: 22)
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.22)))
    }
}

/// App icons as they are; commands get a small colored tile.
private struct LauncherIcon: View {
    let item: LauncherItem
    let size: CGFloat

    var body: some View {
        switch item.icon {
        case .file(let url):
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: size, height: size)
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
        }
    }

    private var tint: Color {
        switch item.action {
        case .shortcut(let action): action.feature?.tint ?? .gray
        case .toggle(let feature): feature.tint
        case .webSearch: .blue
        case .copy: .orange
        case .system, .openApp: .gray
        }
    }
}

/// Blurs the desktop and windows behind the launcher, not just its own content.
private struct BlurBehind: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
