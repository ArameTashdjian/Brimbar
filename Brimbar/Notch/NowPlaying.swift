import AppKit

enum MusicPlayer: String, CaseIterable, Sendable {
    case spotify = "com.spotify.client"
    case music = "com.apple.Music"

    var name: String {
        switch self {
        case .spotify: "Spotify"
        case .music: "Music"
        }
    }
}

struct Track: Equatable, Sendable {
    var player: MusicPlayer
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var position: Double
    var isPlaying: Bool
    var artworkURL: URL?
    /// When `position` was read, to move the progress bar between checks.
    var readAt: Date

    func currentPosition(at date: Date = .now) -> Double {
        guard isPlaying else { return position }
        return min(duration, position + date.timeIntervalSince(readAt))
    }

    func isSameSong(as other: Track?) -> Bool {
        other?.player == player && other?.title == title && other?.artist == artist
    }
}

/// What Spotify or Music is playing, read through their AppleScript support.
/// Never launches a player that isn't already open.
@Observable
final class NowPlaying {
    private(set) var track: Track?
    private(set) var artwork: NSImage?
    /// A player that said no to being controlled. Shown as a hint to allow it.
    private(set) var deniedPlayer: MusicPlayer?

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let queue = DispatchQueue(label: "app.brimbar.nowplaying")
    @ObservationIgnored private var artworkKey: String?

    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        track = nil
        artwork = nil
    }

    #if DEBUG
    func preview(_ track: Track?, artwork: NSImage?) {
        stop()
        self.track = track
        self.artwork = artwork
    }
    #endif

    func refresh() {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let players = MusicPlayer.allCases.filter { running.contains($0.rawValue) }
        guard !players.isEmpty else {
            apply([])
            return
        }
        queue.async {
            let results = players.map { ($0, Self.read($0)) }
            Task { @MainActor in self.apply(results) }
        }
    }

    func send(_ command: PlayerCommand) {
        guard let player = track?.player else { return }
        // Show the change right away; the next check confirms it.
        if command == .playPause, var current = track {
            current.position = current.currentPosition()
            current.readAt = .now
            current.isPlaying.toggle()
            track = current
        }
        queue.async {
            _ = Self.run("tell application id \"\(player.rawValue)\" to \(command.script)")
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                self.refresh()
            }
        }
    }

    private func apply(_ results: [(MusicPlayer, ReadResult)]) {
        deniedPlayer = results.first { $0.1 == .denied }?.0
        let tracks = results.compactMap { if case .track(let t) = $0.1 { t } else { nil } }
        // Prefer whatever is actually playing.
        let new = tracks.first(where: \.isPlaying) ?? tracks.first
        if new.map({ !$0.isSameSong(as: track) }) ?? true { artwork = nil }
        track = new
        if let new { loadArtwork(for: new) }
    }

    // MARK: Artwork

    private func loadArtwork(for track: Track) {
        let key = "\(track.player.rawValue)|\(track.title)|\(track.artist)"
        guard key != artworkKey || artwork == nil else { return }
        artworkKey = key

        if let url = track.artworkURL {
            Task {
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                      artworkKey == key else { return }
                artwork = NSImage(data: data)
            }
        } else if track.player == .music {
            queue.async {
                let data = Self.run("tell application id \"com.apple.Music\" to get raw data of artwork 1 of current track")?.data
                Task { @MainActor in
                    guard self.artworkKey == key, let data else { return }
                    self.artwork = NSImage(data: data)
                }
            }
        }
    }

    // MARK: AppleScript (background queue only)

    enum ReadResult: Equatable, Sendable {
        case track(Track)
        case stopped
        case denied
    }

    private nonisolated static func read(_ player: MusicPlayer) -> ReadResult {
        // Spotify reports duration in milliseconds and has an artwork URL; Music uses seconds.
        let extra = player == .spotify ? ", (duration of t) / 1000, artwork url of t" : ", duration of t"
        let script = """
        tell application id "\(player.rawValue)"
            if player state is stopped then return "stopped"
            set t to current track
            return {player state as string, name of t, artist of t, album of t, player position\(extra)}
        end tell
        """
        var error: NSDictionary?
        guard let result = NSAppleScript(source: script)?.executeAndReturnError(&error) else {
            // -1743: the user said no in Privacy & Security → Automation.
            return (error?[NSAppleScript.errorNumber] as? Int) == -1743 ? .denied : .stopped
        }
        guard result.numberOfItems >= 6 else { return .stopped }
        func text(_ i: Int) -> String { result.atIndex(i)?.stringValue ?? "" }
        func number(_ i: Int) -> Double { result.atIndex(i).map { $0.doubleValue } ?? 0 }
        return .track(Track(
            player: player,
            title: text(2), artist: text(3), album: text(4),
            duration: number(6), position: number(5),
            isPlaying: text(1) == "playing",
            artworkURL: result.numberOfItems >= 7 ? URL(string: text(7)) : nil,
            readAt: .now
        ))
    }

    @discardableResult
    private nonisolated static func run(_ source: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        return NSAppleScript(source: source)?.executeAndReturnError(&error)
    }
}

nonisolated enum PlayerCommand: Sendable {
    case playPause, next, previous

    var script: String {
        switch self {
        case .playPause: "playpause"
        case .next: "next track"
        case .previous: "previous track"
        }
    }
}
