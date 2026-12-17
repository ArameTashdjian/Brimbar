import SwiftUI
import UniformTypeIdentifiers

/// Black shape that hangs from the top of the screen. The top corners curve outward
/// into the menu bar, like the real notch.
nonisolated struct NotchShape: Shape {
    var ear: CGFloat
    var bottom: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(ear, bottom) }
        set { ear = newValue.first; bottom = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let left = rect.minX + ear, right = rect.maxX - ear
        let r = min(bottom, (right - left) / 2, rect.height / 2)
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: left, y: rect.minY + ear), control: CGPoint(x: left, y: rect.minY))
        p.addLine(to: CGPoint(x: left, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: left + r, y: rect.maxY), control: CGPoint(x: left, y: rect.maxY))
        p.addLine(to: CGPoint(x: right - r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: right, y: rect.maxY - r), control: CGPoint(x: right, y: rect.maxY))
        p.addLine(to: CGPoint(x: right, y: rect.minY + ear))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: right, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

struct NotchView: View {
    let model: NotchModel
    @Environment(AppState.self) private var state

    private enum Mode: Equatable {
        case idle, live, hud(NotchHUD), open
    }

    private var mode: Mode {
        if model.isOpen { return .open }
        if let hud = model.hud { return .hud(hud) }
        if state.notchSettings.nowPlaying, state.nowPlaying.track?.isPlaying == true { return .live }
        return .idle
    }

    /// Body size, not counting the ears.
    private var size: CGSize {
        let notch = model.notchSize
        switch mode {
        case .idle: return notch
        case .live: return CGSize(width: notch.width + 2 * (notch.height + 10), height: notch.height)
        case .hud: return CGSize(width: notch.width + 2 * 96, height: notch.height)
        case .open: return NotchModel.openSize
        }
    }

    var body: some View {
        let ear = mode == .open ? 14 : NotchModel.ear
        let bottom: CGFloat = mode == .open ? 26 : 10
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                NotchShape(ear: ear, bottom: bottom).fill(.black)
                content
                    .padding(.horizontal, ear)
                    .clipShape(NotchShape(ear: ear, bottom: bottom))
            }
            .frame(width: size.width + 2 * ear, height: size.height)
            .shadow(color: .black.opacity(mode == .open ? 0.45 : 0), radius: 16, y: 6)
            // Without a real notch there's nothing to hide behind, so stay out of sight until needed.
            .opacity(!model.hasNotch && mode == .idle ? 0 : 1)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.36, dampingFraction: 0.82), value: mode)
        .animation(.spring(response: 0.36, dampingFraction: 0.82), value: model.notchSize)
        .environment(\.colorScheme, .dark)
        .onDrop(of: [.fileURL], isTargeted: Binding(get: { model.isDropTarget }, set: { model.isDropTarget = $0 })) { providers in
            guard state.notchSettings.shelf else { return false }
            return state.shelf.accept(providers)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .idle:
            Color.clear
        case .live:
            LiveActivity(nowPlaying: state.nowPlaying, height: model.notchSize.height)
                .transition(.opacity)
        case .hud(let hud):
            HUDView(hud: hud, height: model.notchSize.height)
                .transition(.opacity)
        case .open:
            OpenNotch(notchSize: model.notchSize, isDropTarget: model.isDropTarget)
                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
        }
    }
}

// MARK: Closed states

/// Album art on the left of the notch and moving bars on the right while music plays.
private struct LiveActivity: View {
    let nowPlaying: NowPlaying
    let height: CGFloat

    var body: some View {
        HStack {
            Artwork(image: nowPlaying.artwork, size: height - 10, corner: 5)
            Spacer()
            MusicBars(color: .white.opacity(0.8))
                .frame(width: height - 14, height: height - 16)
        }
        .padding(.horizontal, 6)
        .frame(height: height)
    }
}

struct MusicBars: View {
    var color: Color
    var isPlaying = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 12, paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                HStack(alignment: .center, spacing: geo.size.width * 0.12) {
                    ForEach(0..<4, id: \.self) { i in
                        let wave = isPlaying ? (sin(t * (5 + Double(i) * 1.7) + Double(i)) + 1) / 2 : 0.15
                        Capsule()
                            .fill(color)
                            .frame(height: max(3, geo.size.height * (0.25 + 0.75 * wave)))
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }
}

private struct HUDView: View {
    let hud: NotchHUD
    let height: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 22)
            Spacer()
            switch hud {
            case .charging(let level, _):
                Text("\(level)%")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
                    .monospacedDigit()
            default:
                LevelBar(value: level, tint: tint)
                    .frame(width: 64, height: 5)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: height)
    }

    private var level: Double {
        switch hud {
        case .volume(let v, let muted): muted ? 0 : Double(v)
        case .brightness(let b, let dim): dim > 0 ? 1 - dim / Dimmer.maxAmount : Double(b)
        case .charging(let l, _): Double(l) / 100
        case .keyboard(let l): Double(l)
        }
    }

    private var symbol: String {
        switch hud {
        case .volume(let v, let muted):
            if muted || v == 0 { return "speaker.slash.fill" }
            return v < 0.34 ? "speaker.wave.1.fill" : v < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        case .brightness(let b, let dim):
            if dim > 0 { return "moon.fill" }
            return b < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .charging(_, let plugged):
            return plugged ? "bolt.fill" : "battery.75percent"
        case .keyboard(let l):
            return l == 0 ? "light.min" : "light.max"
        }
    }

    private var tint: Color {
        switch hud {
        case .brightness(_, let dim) where dim > 0: .indigo
        case .charging(_, let plugged): plugged ? .green : .white
        default: .white
        }
    }
}

struct LevelBar: View {
    let value: Double
    var tint: Color = .white

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule().fill(tint)
                    .frame(width: geo.size.width * min(max(value, 0), 1))
            }
        }
        .animation(.snappy(duration: 0.15), value: value)
    }
}

// MARK: Open panel

private struct OpenNotch: View {
    let notchSize: CGSize
    let isDropTarget: Bool
    @Environment(AppState.self) private var state

    var body: some View {
        let settings = state.notchSettings
        VStack(spacing: 0) {
            // Header sits beside the notch, in the menu bar strip.
            HStack {
                Text(Date.now, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
                if settings.battery, let level = state.battery.level {
                    BatteryBadge(level: level, isCharging: state.battery.isCharging || state.battery.isPluggedIn)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 18)
            .frame(height: notchSize.height)

            HStack(alignment: .top, spacing: 14) {
                if settings.nowPlaying {
                    NowPlayingCard(nowPlaying: state.nowPlaying)
                        .frame(width: 262)
                }
                if settings.calendar {
                    if settings.nowPlaying { divider }
                    CalendarList(calendar: state.calendar)
                        .frame(maxWidth: .infinity)
                }
                if settings.shelf {
                    if settings.nowPlaying || settings.calendar { divider }
                    ShelfView(shelf: state.shelf, isDropTarget: isDropTarget)
                        .frame(maxWidth: .infinity)
                }
                if !settings.nowPlaying && !settings.calendar && !settings.shelf {
                    Spacer()
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 16)
            .frame(maxHeight: .infinity)
        }
        .foregroundStyle(.white)
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.1)).frame(width: 1).padding(.vertical, 4)
    }
}

private struct BatteryBadge: View {
    let level: Int
    let isCharging: Bool

    var body: some View {
        HStack(spacing: 5) {
            Text("\(level)%").monospacedDigit()
                .foregroundStyle(.white.opacity(0.7))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.5), lineWidth: 1)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isCharging ? .green : level <= 20 ? .red : .white)
                    .frame(width: max(2, 18 * Double(level) / 100))
                    .padding(2)
                if isCharging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black, radius: 1)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: 24, height: 11)
        }
    }
}

struct Artwork: View {
    let image: NSImage?
    let size: CGFloat
    var corner: CGFloat = 10

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [.purple, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// The playing app's icon, tucked into the corner of the artwork.
private struct AppBadge: View {
    let bundleID: String

    static func name(of bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 26, height: 26)
                .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                .offset(x: 6, y: 6)
        }
    }
}

private struct NowPlayingCard: View {
    let nowPlaying: NowPlaying

    var body: some View {
        if let track = nowPlaying.track {
            HStack(alignment: .top, spacing: 12) {
                Artwork(image: nowPlaying.artwork, size: 86, corner: 12)
                    .overlay(alignment: .bottomTrailing) { AppBadge(bundleID: track.app) }
                    .onTapGesture { open(track.app) }
                    .help("Open \(AppBadge.name(of: track.app))")
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(track.artist).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    Spacer(minLength: 6)
                    Progress(track: track)
                    Controls(isPlaying: track.isPlaying) { nowPlaying.send($0) }
                        .padding(.top, 2)
                }
            }
            .frame(height: 112, alignment: .top)
        } else if let player = nowPlaying.deniedPlayer {
            Placeholder(symbol: "music.note", text: "Allow Brimbar to control \(player.name)") {
                Button("Open Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                }
            }
        } else {
            Placeholder(symbol: "music.note", text: "Nothing playing") {
                HStack {
                    Button("Music") { launch(.music) }
                    Button("Spotify") { launch(.spotify) }
                }
            }
        }
    }

    private func open(_ bundleID: String) {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            app.activate()
        }
    }

    private func launch(_ player: MusicPlayer) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.rawValue) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    private struct Progress: View {
        let track: Track

        var body: some View {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let position = track.currentPosition(at: context.date)
                VStack(spacing: 3) {
                    LevelBar(value: track.duration > 0 ? position / track.duration : 0)
                        .frame(height: 4)
                    HStack {
                        Text(time(position))
                        Spacer()
                        Text("-" + time(max(0, track.duration - position)))
                    }
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.5))
                }
            }
        }

        private func time(_ seconds: Double) -> String {
            let s = Int(seconds.rounded(.down))
            return String(format: "%d:%02d", s / 60, s % 60)
        }
    }

    private struct Controls: View {
        let isPlaying: Bool
        let send: (PlayerCommand) -> Void

        var body: some View {
            HStack(spacing: 0) {
                button("backward.fill", 14) { send(.previous) }
                button(isPlaying ? "pause.fill" : "play.fill", 20) { send(.playPause) }
                button("forward.fill", 14) { send(.next) }
            }
            .frame(maxWidth: .infinity)
        }

        private func button(_ symbol: String, _ size: CGFloat, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: size, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(maxWidth: .infinity, minHeight: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
        }
    }
}

/// Dims and shrinks a little while pressed.
private struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.5 : 1)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.12), value: configuration.isPressed)
    }
}

private struct Placeholder<Actions: View>: View {
    let symbol: String
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 20))
                .foregroundStyle(.white.opacity(0.35))
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
            actions
                .controlSize(.small)
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct CalendarList: View {
    let calendar: TodayCalendar

    var body: some View {
        if !calendar.isAllowed {
            Placeholder(symbol: "calendar", text: "Show today's events") {
                Button("Allow") { calendar.requestAccess() }
            }
        } else if calendar.events.isEmpty {
            Placeholder(symbol: "calendar", text: "Nothing else today") { EmptyView() }
        } else {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(calendar.events.prefix(4)) { event in
                    HStack(alignment: .top, spacing: 7) {
                        Capsule().fill(Color(nsColor: event.color)).frame(width: 3, height: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(event.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Text(when(event))
                                .font(.system(size: 10.5))
                                .foregroundStyle(event.start <= .now && !event.isAllDay ? Color.green : .white.opacity(0.5))
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
            }
        }
    }

    private func when(_ event: TodayCalendar.Event) -> String {
        if event.isAllDay { return "All day" }
        if event.start <= .now { return "Now · until \(event.end.formatted(date: .omitted, time: .shortened))" }
        return "\(event.start.formatted(date: .omitted, time: .shortened)) – \(event.end.formatted(date: .omitted, time: .shortened))"
    }
}

private struct ShelfView: View {
    let shelf: FileShelf
    let isDropTarget: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if shelf.files.isEmpty || isDropTarget {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .foregroundStyle(isDropTarget ? Color.accentColor : .white.opacity(0.25))
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(isDropTarget ? Color.accentColor.opacity(0.15) : .clear)
                    )
                    .overlay {
                        VStack(spacing: 6) {
                            Image(systemName: "tray.and.arrow.down.fill")
                                .font(.system(size: 20))
                                .symbolEffect(.bounce, value: isDropTarget)
                            Text("Drop files here").font(.system(size: 12))
                        }
                        .foregroundStyle(isDropTarget ? Color.accentColor : .white.opacity(0.5))
                    }
            } else {
                HStack {
                    Text("\(shelf.files.count) \(shelf.files.count == 1 ? "file" : "files")")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                    Spacer()
                    iconButton("square.and.arrow.up", help: "AirDrop all") { shelf.airDrop() }
                    iconButton("xmark", help: "Clear shelf") { shelf.clear() }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(shelf.files, id: \.self) { url in
                            ShelfItem(url: url, shelf: shelf)
                        }
                    }
                }
            }
        }
        .onAppear { shelf.prune() }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(.white.opacity(0.1), in: Circle())
        }
        .buttonStyle(PressStyle())
        .help(help)
    }
}

private struct ShelfItem: View {
    let url: URL
    let shelf: FileShelf
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: FileIcons.icon(for: url, size: 44))
                .resizable()
                .frame(width: 44, height: 44)
            Text(FileManager.default.displayName(atPath: url.path))
                .font(.system(size: 10))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(width: 76)
        }
        .padding(5)
        .background(.white.opacity(isHovering ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { isHovering = $0 }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Divider()
            Button("Remove from Shelf") { shelf.remove(url) }
        }
        .help(url.path)
    }
}
