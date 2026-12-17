import AppKit
import Combine

enum Player: String, CaseIterable {
    case spotify = "com.spotify.client"
    case music = "com.apple.Music"
}

struct TrackInfo: Equatable {
    let player: Player
    let playing: Bool
    let title: String
    let artist: String
    let album: String
    let artURL: String
    let position: Double
    let duration: Double
}

/// Reads Music and Spotify through AppleScript. MediaRemote is closed to third-party apps
/// since macOS 15.4, so only these two players are supported.
@MainActor
final class NowPlaying: ObservableObject {
    @Published private(set) var track: TrackInfo?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var isPlaying = false
    @Published private(set) var stamp = Date()

    private let queue = DispatchQueue(label: "freenotch.nowplaying")
    private var artKey = ""
    private var timer: Timer?
    private var busy = false

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    func refresh() {
        guard !busy else { return }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let players = Player.allCases.filter { running.contains($0.rawValue) }
        guard !players.isEmpty else { apply(nil); return }
        busy = true
        queue.async { [weak self] in
            let infos = players.compactMap { NowPlaying.query($0) }
            let best = infos.first(where: \.playing) ?? infos.first
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.busy = false
                    self?.apply(best)
                }
            }
        }
    }

    func send(_ command: String) {
        guard let player = track?.player else { return }
        if command == "playpause" { isPlaying.toggle() }
        queue.async { [weak self] in
            _ = NowPlaying.run("tell application id \"\(player.rawValue)\" to \(command)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    func openPlayer() {
        let id = track?.player.rawValue ?? Player.music.rawValue
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    private func apply(_ info: TrackInfo?) {
        if info != track { track = info }
        stamp = Date()
        let playing = info?.playing ?? false
        if playing != isPlaying { isPlaying = playing }

        guard let info else {
            artwork = nil
            artKey = ""
            return
        }
        let key = "\(info.player.rawValue)|\(info.title)|\(info.album)"
        guard key != artKey else { return }
        artKey = key
        artwork = nil

        switch info.player {
        case .spotify:
            guard let url = URL(string: info.artURL) else { return }
            Task { [weak self] in
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                      let image = NSImage(data: data) else { return }
                if self?.artKey == key { self?.artwork = image }
            }
        case .music:
            queue.async { [weak self] in
                let data = NowPlaying.run(
                    "tell application id \"com.apple.Music\" to get raw data of artwork 1 of current track")?.data
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.artKey == key, let data, let image = NSImage(data: data) else { return }
                        self.artwork = image
                    }
                }
            }
        }
    }

    nonisolated private static func query(_ player: Player) -> TrackInfo? {
        let duration = player == .spotify ? "((duration of t) / 1000)" : "(duration of t)"
        let art = player == .spotify ? "(artwork url of t)" : "\"\""
        let source = """
        tell application id "\(player.rawValue)"
            if player state is stopped then return ""
            set t to current track
            return (player state as string) & "||" & (name of t) & "||" & (artist of t) & "||" & (album of t) & "||" & \(art) & "||" & (player position as string) & "||" & (\(duration) as string)
        end tell
        """
        guard let text = run(source)?.stringValue else { return nil }
        let parts = text.components(separatedBy: "||")
        guard parts.count == 7 else { return nil }
        func number(_ s: String) -> Double { Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        return TrackInfo(player: player, playing: parts[0] == "playing", title: parts[1],
                         artist: parts[2], album: parts[3], artURL: parts[4],
                         position: number(parts[5]), duration: number(parts[6]))
    }

    nonisolated static func run(_ source: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil ? result : nil
    }
}
