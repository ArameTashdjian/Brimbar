import AppKit

/// One row in the launcher.
struct LauncherItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case app, command, calculator, web

        /// What Return does, shown in the footer.
        var actionName: String {
            switch self {
            case .app: "Open application"
            case .command: "Run command"
            case .calculator: "Copy answer"
            case .web: "Search Google"
            }
        }

        var label: String {
            switch self {
            case .app: "Application"
            case .command: "Command"
            case .calculator, .web: ""
            }
        }
    }

    enum Icon: Equatable {
        case file(URL)
        case symbol(String)
    }

    enum Action: Equatable {
        case openApp(URL)
        case shortcut(ShortcutAction)
        case system(SystemCommand)
        case toggle(Feature)
        case copy(String)
        case webSearch(String)
    }

    /// Stable, used to remember how often it's picked.
    let id: String
    let kind: Kind
    let title: String
    let subtitle: String
    let icon: Icon
    let action: Action
    var keywords: [String] = []
}

/// One choice in the ⌘K menu.
struct LauncherAction: Identifiable {
    let title: String
    let symbol: String
    var isPrimary = false
    var isDestructive = false
    let run: () -> Void
    var id: String { title }
}

/// Actions outside Brimbar.
enum SystemCommand: String, CaseIterable {
    case lockScreen, sleep, displayOff, systemSettings, emptyClipboard

    var title: String {
        switch self {
        case .lockScreen: "Lock screen"
        case .sleep: "Sleep"
        case .displayOff: "Turn display off"
        case .systemSettings: "System Settings"
        case .emptyClipboard: "Clear clipboard"
        }
    }

    var symbol: String {
        switch self {
        case .lockScreen: "lock"
        case .sleep: "moon.zzz"
        case .displayOff: "display"
        case .systemSettings: "gearshape"
        case .emptyClipboard: "clipboard"
        }
    }

    var keywords: [String] {
        switch self {
        case .lockScreen: ["lock", "away"]
        case .sleep: ["sleep", "suspend"]
        case .displayOff: ["screen", "monitor", "off", "dark"]
        case .systemSettings: ["preferences", "settings"]
        case .emptyClipboard: ["clipboard", "empty", "clear"]
        }
    }

    func run() {
        switch self {
        case .lockScreen:
            // The same call as Control-Command-Q.
            typealias Lock = @convention(c) () -> Void
            if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
               let symbol = dlsym(handle, "SACLockScreenImmediate") {
                unsafeBitCast(symbol, to: Lock.self)()
            }
        case .sleep:
            Self.pmset("sleepnow")
        case .displayOff:
            Self.pmset("displaysleepnow")
        case .systemSettings:
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
        case .emptyClipboard:
            NSPasteboard.general.clearContents()
        }
    }

    private static func pmset(_ argument: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = [argument]
        try? process.run()
    }
}

/// Finds apps and actions as you type, ranked by how well they match and how often you pick them.
@Observable
final class Launcher {
    private(set) var apps: [LauncherItem] = []
    @ObservationIgnored private var indexedAt: Date?
    @ObservationIgnored private var usage: [String: Usage] = Launcher.loadUsage()

    struct Usage: Codable {
        var count: Int
        var last: Date
    }

    nonisolated static let appFolders: [URL] = [
        "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
        NSHomeDirectory() + "/Applications", "/System/Library/CoreServices/Applications",
        "/System/Cryptexes/App/System/Applications",
    ].map { URL(fileURLWithPath: $0) }

    /// Re-reads the app folders if the list is older than a few minutes. Off the main thread.
    func refreshApps(force: Bool = false) async {
        if !force, let indexedAt, Date.now.timeIntervalSince(indexedAt) < 300 { return }
        indexedAt = .now
        apps = await Task.detached(priority: .userInitiated) { Launcher.scanApps() }.value
    }

    nonisolated static func scanApps() -> [LauncherItem] {
        var seen: Set<String> = []
        var found: [LauncherItem] = []
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        let urls = appFolders.flatMap { folder in
            // Not .skipsHiddenFiles: /Applications/Safari.app is a link macOS marks hidden.
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        } + [finder]
        for link in urls where link.pathExtension == "app" && !link.lastPathComponent.hasPrefix(".") {
            let url = link.resolvingSymlinksInPath() // Safari's real place, so its icon has no link arrow.
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            let bundleID = Bundle(url: url)?.bundleIdentifier ?? url.path
            guard seen.insert(bundleID).inserted else { continue }
            found.append(LauncherItem(id: "app:" + bundleID, kind: .app, title: name, subtitle: "",
                                      icon: .file(url), action: .openApp(url)))
        }
        return found
    }

    /// Brimbar's own actions, for features that are on.
    func commands(features: FeatureStore) -> [LauncherItem] {
        var items: [LauncherItem] = ShortcutAction.allCases.compactMap { action in
            guard action != .launcher else { return nil }
            if let feature = action.feature, !features.isOn(feature) { return nil }
            let isSnap = action.snapPosition != nil
            let title = switch action {
            case .keyboardLightUp: "Brighten keyboard light"
            case .keyboardLightDown: "Dim keyboard light"
            case .openSettings: "Brimbar settings"
            default: action.name
            }
            return LauncherItem(id: "brimbar:" + action.rawValue, kind: .command, title: title,
                                subtitle: isSnap ? "Window" : "Brimbar",
                                icon: .symbol(isSnap ? "rectangle.split.2x1" : action.feature?.symbol ?? "gearshape"),
                                action: .shortcut(action),
                                keywords: isSnap ? ["snap", "window", "move", "resize"] : [])
        }
        for feature in [Feature.keepAwake, .subzeroDimming] where feature.isBuilt {
            let on = features.isOn(feature)
            items.append(LauncherItem(id: "toggle:" + feature.rawValue, kind: .command,
                                      title: "\(on ? "Turn off" : "Turn on") \(feature.name)",
                                      subtitle: "Brimbar", icon: .symbol(feature.symbol), action: .toggle(feature),
                                      keywords: [feature.name, "toggle"]))
        }
        items += SystemCommand.allCases.map { command in
            LauncherItem(id: "system:" + command.rawValue, kind: .command, title: command.title, subtitle: "System",
                         icon: .symbol(command.symbol), action: .system(command), keywords: command.keywords)
        }
        return items
    }

    struct Section: Identifiable {
        let title: String
        let items: [LauncherItem]
        var id: String { title }
    }

    struct Page {
        var calculator: LauncherItem?
        var sections: [Section] = []
        /// In the order the arrow keys move through them.
        var items: [LauncherItem] { (calculator.map { [$0] } ?? []) + sections.flatMap(\.items) }
    }

    /// Everything to show for a query. An empty query shows what you use most, then commands.
    func page(for query: String, features: FeatureStore) -> Page {
        let query = query.trimmingCharacters(in: .whitespaces)
        let commands = commands(features: features)
        var page = Page()
        guard !query.isEmpty else {
            let recent = (apps + commands).filter { usage[$0.id] != nil }
                .sorted { boost($0.id) > boost($1.id) }
                .prefix(6)
            if !recent.isEmpty { page.sections.append(Section(title: "Suggestions", items: Array(recent))) }
            let rest = commands.filter { item in !recent.contains { $0.id == item.id } }.prefix(8)
            page.sections.append(Section(title: "Commands", items: Array(rest)))
            return page
        }
        if let value = Calculator.evaluate(query) {
            page.calculator = LauncherItem(id: "calc", kind: .calculator, title: Calculator.format(value), subtitle: query,
                                           icon: .symbol("equal"), action: .copy(Calculator.format(value)))
        }
        let ranked = ranked(query, in: apps + commands)
        if !ranked.isEmpty { page.sections.append(Section(title: "Results", items: ranked)) }
        page.sections.append(Section(title: "Search", items: [
            LauncherItem(id: "web", kind: .web, title: "Search Google for “\(query)”", subtitle: "",
                         icon: .symbol("globe"), action: .webSearch(query)),
        ]))
        return page
    }

    /// The rows in order, as a flat list.
    func results(for query: String, features: FeatureStore) -> [LauncherItem] {
        page(for: query, features: features).items
    }

    private func ranked(_ query: String, in all: [LauncherItem], limit: Int = 12) -> [LauncherItem] {
        let running = Self.runningIDs()
        return all.compactMap { item -> (LauncherItem, Double)? in
            let title = Self.score(query, item.title)
            let keyword = item.keywords.map { Self.score(query, $0) * 0.8 }.max() ?? 0
            let best = max(title, keyword)
            // Open apps are a little more likely to be what you want.
            let open = item.kind == .app && running.contains(String(item.id.dropFirst("app:".count))) ? 2.0 : 0
            return best > 0 ? (item, best + boost(item.id) + open) : nil
        }
        .sorted { $0.1 > $1.1 }
        .prefix(limit)
        .map(\.0)
    }

    /// Bundle IDs of apps that are open now, for the dot under their icon.
    static func runningIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    /// What ⌘K offers for a row. The first is what Return does.
    func actions(for item: LauncherItem) -> [LauncherAction] {
        var actions = [LauncherAction(title: item.kind.actionName, symbol: "return", isPrimary: true) { [weak self] in
            self?.run(item)
        }]
        switch item.action {
        case .openApp(let url):
            actions.append(LauncherAction(title: "Show in Finder", symbol: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            })
            actions.append(LauncherAction(title: "Copy path", symbol: "doc.on.doc") {
                Self.copy(url.path)
            })
            let bundleID = String(item.id.dropFirst("app:".count))
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                actions.append(LauncherAction(title: "Quit \(item.title)", symbol: "xmark.circle", isDestructive: true) {
                    app.terminate()
                })
            }
        case .webSearch(let query):
            actions.append(LauncherAction(title: "Copy text", symbol: "doc.on.doc") { Self.copy(query) })
        case .copy(let text):
            actions.append(LauncherAction(title: "Paste answer", symbol: "doc.on.clipboard") {
                AppState.shared.clipboard.paste(ClipItem(text: text, date: .now))
            })
        default:
            break
        }
        return actions
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func run(_ item: LauncherItem) {
        if item.id != "calc", item.id != "web" { record(item.id) }
        switch item.action {
        case .openApp(let url):
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        case .shortcut(let action):
            AppState.shared.perform(action)
        case .system(let command):
            command.run()
        case .toggle(let feature):
            let features = AppState.shared.features
            features.set(feature, on: !features.isOn(feature))
        case .copy(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case .webSearch(let query):
            var parts = URLComponents(string: "https://www.google.com/search")!
            parts.queryItems = [URLQueryItem(name: "q", value: query)]
            if let url = parts.url { NSWorkspace.shared.open(url) }
        }
    }

    // MARK: Ranking

    /// 0 for no match. Whole-name and start-of-name matches beat matches inside words.
    nonisolated static func score(_ query: String, _ text: String) -> Double {
        let q = query.lowercased(), t = text.lowercased()
        guard !q.isEmpty, !t.isEmpty else { return 0 }
        if t == q { return 100 }
        if t.hasPrefix(q) { return 80 + 10 * Double(q.count) / Double(t.count) }
        let words = t.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "." || $0 == "_" })
        if words.contains(where: { $0.hasPrefix(q) }) { return 60 }
        // Initials: "vsc" for Visual Studio Code.
        let initials = String(words.compactMap(\.first))
        if q.count > 1, initials.hasPrefix(q) { return 55 }
        if t.contains(q) { return 40 }
        // Letters in order with gaps: "sfri" for Safari. Fewer gaps score higher.
        // The first letter must start a word, so "saf" doesn't match "Turn Display Off".
        // Two letters match far too much this way ("cl" in Calculator), so it starts at three.
        guard q.count >= 3, let first = q.first, words.contains(where: { $0.first == first }) else { return 0 }
        var index = t.startIndex, gaps = 0, last: String.Index?
        if let start = words.first(where: { $0.first == first }) { index = start.startIndex }
        for ch in q {
            guard let found = t[index...].firstIndex(of: ch) else { return 0 }
            if let last, t.index(after: last) != found { gaps += 1 }
            last = found
            index = t.index(after: found)
        }
        return q.count < 2 ? 0 : max(30 - Double(gaps) * 5, 5)
    }

    /// Up to about 25 points for things picked often and lately.
    private func boost(_ id: String) -> Double {
        guard let use = usage[id] else { return 0 }
        let days = Date.now.timeIntervalSince(use.last) / 86_400
        return min(Double(use.count), 15) + max(10 - days, 0)
    }

    func record(_ id: String) {
        var use = usage[id] ?? Usage(count: 0, last: .now)
        use.count += 1
        use.last = .now
        usage[id] = use
        UserDefaults.standard.set(try? JSONEncoder().encode(usage), forKey: Self.usageKey)
    }

    #if DEBUG
    func resetUsage(_ value: [String: Usage] = [:]) { usage = value }
    var savedUsage: [String: Usage] { usage }
    #endif

    private static let usageKey = "launcher.usage"

    private static func loadUsage() -> [String: Usage] {
        guard let data = UserDefaults.standard.data(forKey: usageKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Usage].self, from: data)) ?? [:]
    }
}

// MARK: Calculator

/// Small, safe math: + - * / ^ %, parentheses, decimals. "x" and "×" also multiply.
/// Only answers when there's an operator, so typing a plain number doesn't show a result.
nonisolated enum Calculator {
    static func evaluate(_ text: String) -> Double? {
        let cleaned = text.lowercased()
            .replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: " ", with: "")
        let withX = cleaned.replacingOccurrences(of: "x", with: "*")
        guard withX.contains(where: { "+-*/^%".contains($0) }),
              withX.allSatisfy({ "0123456789.+-*/^%()".contains($0) }) else { return nil }
        var parser = Parser(Array(withX))
        guard let value = parser.expression(), parser.atEnd, value.isFinite else { return nil }
        // "-5" alone isn't a calculation.
        if Double(withX) != nil { return nil }
        return value
    }

    static func format(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 10
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private struct Parser {
        let chars: [Character]
        var i = 0
        init(_ chars: [Character]) { self.chars = chars }

        var atEnd: Bool { i == chars.count }

        mutating func expression() -> Double? {
            guard var value = term() else { return nil }
            while i < chars.count, chars[i] == "+" || chars[i] == "-" {
                let op = chars[i]; i += 1
                guard let rhs = term() else { return nil }
                value = op == "+" ? value + rhs : value - rhs
            }
            return value
        }

        mutating func term() -> Double? {
            guard var value = power() else { return nil }
            while i < chars.count, "*/%".contains(chars[i]) {
                let op = chars[i]; i += 1
                guard let rhs = power() else { return nil }
                switch op {
                case "*": value *= rhs
                case "/": value /= rhs
                default: value = value.truncatingRemainder(dividingBy: rhs)
                }
            }
            return value
        }

        mutating func power() -> Double? {
            guard let base = unary() else { return nil }
            if i < chars.count, chars[i] == "^" {
                i += 1
                guard let exponent = power() else { return nil } // Right to left: 2^3^2 = 2^9.
                return pow(base, exponent)
            }
            return base
        }

        mutating func unary() -> Double? {
            if i < chars.count, chars[i] == "-" { i += 1; return unary().map { -$0 } }
            if i < chars.count, chars[i] == "+" { i += 1; return unary() }
            return primary()
        }

        mutating func primary() -> Double? {
            if i < chars.count, chars[i] == "(" {
                i += 1
                guard let value = expression(), i < chars.count, chars[i] == ")" else { return nil }
                i += 1
                return value
            }
            let start = i
            while i < chars.count, chars[i].isNumber || chars[i] == "." { i += 1 }
            guard i > start else { return nil }
            return Double(String(chars[start..<i]))
        }
    }
}

/// Spotlight's ⌘Space. macOS gives it to Spotlight first, so the launcher can only use it once it's off.
nonisolated enum SpotlightShortcut {
    /// Spotlight's entry in macOS's list of system shortcuts.
    private static let id = "64"

    static var isOn: Bool {
        let all = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString)
        guard let entry = (all as? [String: Any])?[id] as? [String: Any] else { return true } // Never changed: on.
        if let enabled = entry["enabled"] as? Bool { return enabled }
        return ((entry["enabled"] as? Int) ?? 1) != 0
    }

    /// Whether this shortcut is the one Spotlight uses.
    static func clashes(with shortcut: Shortcut?) -> Bool {
        guard let shortcut else { return false }
        return shortcut.keyCode == 49 && shortcut.modifiers == UInt32(1 << 8) && isOn // Space, Command only.
    }

    /// Turns off Spotlight's ⌘Space the same way the Keyboard Shortcuts settings do.
    static func turnOff() {
        let entry = "<dict><key>enabled</key><false/><key>value</key><dict><key>parameters</key>"
            + "<array><integer>32</integer><integer>49</integer><integer>1048576</integer></array>"
            + "<key>type</key><string>standard</string></dict></dict>"
        run("/usr/bin/defaults", ["write", "com.apple.symbolichotkeys", "AppleSymbolicHotKeys", "-dict-add", id, entry])
        // Makes the change take effect without logging out.
        run("/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings", ["-u"])
    }

    private static func run(_ path: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try? process.run()
        process.waitUntilExit()
    }
}
