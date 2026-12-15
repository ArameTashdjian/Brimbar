import AppKit

/// Players Brimbar can also reach directly, if the system helper isn't available.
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
    /// Bundle ID of the app that's playing, such as a browser for YouTube.
    var app: String
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var position: Double
    var isPlaying: Bool
    var artworkURL: URL?
    /// When `position` was true, to move the progress bar between updates.
    var readAt: Date

    func currentPosition(at date: Date = .now) -> Double {
        guard isPlaying else { return position }
        let now = position + date.timeIntervalSince(readAt)
        return duration > 0 ? min(duration, now) : now
    }

    func isSameSong(as other: Track?) -> Bool {
        other?.app == app && other?.title == title && other?.artist == artist
    }
}

/// What's playing anywhere on the Mac: browsers (YouTube), Spotify, Music, podcasts.
///
/// macOS only lets Apple's own programs read this, so a small helper runs inside the
/// system's /usr/bin/perl and reports changes as JSON lines (see Helpers/NowPlayingHelper.m).
/// If that ever stops working, Brimbar falls back to asking Spotify and Music directly.
@Observable
final class NowPlaying {
    private(set) var track: Track?
    private(set) var artwork: NSImage?
    /// A player that said no to being controlled (fallback mode only).
    private(set) var deniedPlayer: MusicPlayer?
    private(set) var usesHelper = false

    @ObservationIgnored private var helper: Process?
    @ObservationIgnored private var helperInput: FileHandle?
    @ObservationIgnored private var helperFailures: [Date] = []
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let queue = DispatchQueue(label: "app.brimbar.nowplaying")
    @ObservationIgnored private var artworkKey: String?

    func start() {
        guard !isRunning else { return }
        isRunning = true
        if !startHelper() { startFallback() }
    }

    func stop() {
        isRunning = false
        stopHelper()
        usesHelper = false
        timer?.invalidate()
        timer = nil
        track = nil
        artwork = nil
        artworkKey = nil
    }

    #if DEBUG
    func preview(_ track: Track?, artwork: NSImage?) {
        stop()
        self.track = track
        self.artwork = artwork
    }
    #endif

    func send(_ command: PlayerCommand) {
        guard let current = track else { return }
        // Show the change right away; the next update confirms it.
        if command == .playPause {
            var shown = current
            shown.position = current.currentPosition()
            shown.readAt = .now
            shown.isPlaying.toggle()
            track = shown
        }
        if usesHelper, let input = helperInput {
            try? input.write(contentsOf: Data((command.helperCommand + "\n").utf8))
            return
        }
        guard let player = MusicPlayer(rawValue: current.app) else { return }
        let script = "tell application id \"\(player.rawValue)\" to \(command.script)"
        queue.async {
            Self.run(script)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                self.refreshFallback()
            }
        }
    }

    // MARK: System helper

    private func startHelper() -> Bool {
        guard let resources = Bundle.main.resourceURL else { return false }
        let script = resources.appending(path: "now-playing.pl")
        let library = resources.appending(path: "NowPlayingHelper.dylib")
        let perl = URL(fileURLWithPath: "/usr/bin/perl")
        guard FileManager.default.isExecutableFile(atPath: perl.path),
              FileManager.default.fileExists(atPath: script.path),
              FileManager.default.fileExists(atPath: library.path) else { return false }

        let process = Process()
        process.executableURL = perl
        process.arguments = [script.path, library.path]
        let output = Pipe(), input = Pipe()
        process.standardOutput = output
        process.standardInput = input
        process.standardError = FileHandle.nullDevice

        let lines = LineBuffer()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let messages = lines.append(data).compactMap {
                try? JSONDecoder().decode(HelperMessage.self, from: Data($0.utf8))
            }
            guard !messages.isEmpty else { return }
            Task { @MainActor in messages.forEach { self?.apply($0) } }
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.helperExited() }
        }

        do {
            try process.run()
        } catch {
            return false
        }
        helper = process
        helperInput = input.fileHandleForWriting
        usesHelper = true
        return true
    }

    private func stopHelper() {
        guard let process = helper else { return }
        helper = nil
        process.terminationHandler = nil
        (process.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        try? helperInput?.close() // The helper quits when its input closes.
        helperInput = nil
        if process.isRunning { process.terminate() }
    }

    /// Restarts the helper if it stops. Three failures in a minute: use the fallback instead.
    private func helperExited() {
        helper = nil
        helperInput = nil
        guard isRunning, usesHelper else { return }
        let now = Date.now
        helperFailures = helperFailures.filter { now.timeIntervalSince($0) < 60 } + [now]
        if helperFailures.count >= 3 {
            usesHelper = false
            startFallback()
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(1))
            if isRunning && usesHelper && helper == nil, !startHelper() {
                usesHelper = false
                startFallback()
            }
        }
    }

    private func apply(_ message: HelperMessage) {
        guard isRunning, usesHelper else { return }
        guard let app = message.app, let title = message.title, !title.isEmpty else {
            track = nil
            artwork = nil
            return
        }
        let new = Track(
            app: app,
            title: title,
            artist: message.artist ?? "",
            album: message.album ?? "",
            duration: message.duration ?? 0,
            position: message.elapsed ?? 0,
            isPlaying: message.playing ?? false,
            artworkURL: nil,
            readAt: message.timestamp.map { Date(timeIntervalSince1970: $0) } ?? .now
        )
        if !new.isSameSong(as: track) { artwork = nil }
        if let base64 = message.artwork, let data = Data(base64Encoded: base64) {
            artwork = NSImage(data: data)
        }
        track = new
    }

    // MARK: Fallback: Spotify and Music through AppleScript

    private func startFallback() {
        guard isRunning, timer == nil else { return }
        refreshFallback()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshFallback() }
        }
    }

    private func refreshFallback() {
        guard isRunning, !usesHelper else { return }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let players = MusicPlayer.allCases.filter { running.contains($0.rawValue) }
        guard !players.isEmpty else {
            applyFallback([])
            return
        }
        queue.async {
            let results = players.map { ($0, Self.read($0)) }
            Task { @MainActor in self.applyFallback(results) }
        }
    }

    private func applyFallback(_ results: [(MusicPlayer, ReadResult)]) {
        deniedPlayer = results.first { $0.1 == .denied }?.0
        let tracks = results.compactMap { if case .track(let t) = $0.1 { t } else { nil } }
        // Prefer whatever is actually playing.
        let new = tracks.first(where: \.isPlaying) ?? tracks.first
        if new.map({ !$0.isSameSong(as: track) }) ?? true { artwork = nil }
        track = new
        if let new { loadArtwork(for: new) }
    }

    private func loadArtwork(for track: Track) {
        let key = "\(track.app)|\(track.title)|\(track.artist)"
        guard key != artworkKey || artwork == nil else { return }
        artworkKey = key

        if let url = track.artworkURL {
            Task {
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                      artworkKey == key else { return }
                artwork = NSImage(data: data)
            }
        } else if track.app == MusicPlayer.music.rawValue {
            queue.async {
                let data = Self.run("tell application id \"com.apple.Music\" to get raw data of artwork 1 of current track")?.data
                Task { @MainActor in
                    guard self.artworkKey == key, let data else { return }
                    self.artwork = NSImage(data: data)
                }
            }
        }
    }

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
            app: player.rawValue,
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

/// One line of the helper's output.
nonisolated struct HelperMessage: Decodable, Sendable {
    var app: String?
    var playing: Bool?
    var title: String?
    var artist: String?
    var album: String?
    var duration: Double?
    var elapsed: Double?
    var rate: Double?
    var timestamp: Double?
    var artwork: String?

    enum CodingKeys: String, CodingKey {
        case app, playing, title, artist, album, duration, elapsed, rate, timestamp, artwork
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = try c.decodeIfPresent(String.self, forKey: .app)
        // Accept true/false or 1/0.
        if let flag = try? c.decodeIfPresent(Bool.self, forKey: .playing) {
            playing = flag
        } else {
            playing = (try? c.decodeIfPresent(Double.self, forKey: .playing)).map { $0 != 0 }
        }
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        artist = try? c.decodeIfPresent(String.self, forKey: .artist)
        album = try? c.decodeIfPresent(String.self, forKey: .album)
        duration = try? c.decodeIfPresent(Double.self, forKey: .duration)
        elapsed = try? c.decodeIfPresent(Double.self, forKey: .elapsed)
        rate = try? c.decodeIfPresent(Double.self, forKey: .rate)
        timestamp = try? c.decodeIfPresent(Double.self, forKey: .timestamp)
        artwork = try? c.decodeIfPresent(String.self, forKey: .artwork)
    }
}

/// Splits the helper's output into whole lines. Used from the pipe's reading thread only.
nonisolated final class LineBuffer: @unchecked Sendable {
    private var pending = Data()

    func append(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        while let end = pending.firstIndex(of: 0x0A) {
            lines.append(String(decoding: pending[pending.startIndex..<end], as: UTF8.self))
            pending.removeSubrange(pending.startIndex...end)
        }
        return lines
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

    var helperCommand: String {
        switch self {
        case .playPause: "toggle"
        case .next: "next"
        case .previous: "previous"
        }
    }
}
