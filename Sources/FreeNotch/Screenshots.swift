#if DEBUG
import AppKit
import SwiftUI

/// Debug-only: `FreeNotch --screenshots <dir>` renders each tab offscreen with demo data
/// (no Screen Recording permission needed), writes PNGs and quits. Used for the README.
@MainActor
final class ScreenshotDelegate: NSObject, NSApplicationDelegate {
    private let dir: URL
    private let vm = NotchViewModel()
    private let nowPlaying = NowPlaying()
    private let shelf = ShelfStore()
    private let usage = UsageManager()
    private let costs = CostScanner()
    private let timers = TimerStore()
    private let todos = TodoStore()
    private let clipboard = ClipboardStore()
    private let system = SystemMonitor()
    private var window: NSWindow?

    init(dir: String) {
        self.dir = URL(fileURLWithPath: dir, isDirectory: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        seed()
        let root = ShotStage()
            .environmentObject(vm).environmentObject(nowPlaying).environmentObject(shelf)
            .environmentObject(usage).environmentObject(costs).environmentObject(timers)
            .environmentObject(todos).environmentObject(clipboard).environmentObject(system)
        let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 820, height: 320),
                         styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: root)
        w.orderFrontRegardless()
        window = w

        Task { @MainActor in
            vm.isOpen = true
            let shots: [(String, NotchTab, String?)] = [
                ("home", .home, nil), ("shelf", .shelf, nil), ("agents", .agents, nil),
                ("tools-timer", .tools, "timer"), ("tools-clipboard", .tools, "clipboard"),
            ]
            for (name, tab, pane) in shots {
                if let pane { UserDefaults.standard.set(pane, forKey: "toolPane") }
                vm.tab = tab
                try? await Task.sleep(for: .milliseconds(900))
                capture(name)
            }
            vm.isOpen = false
            vm.live = .music
            w.setContentSize(NSSize(width: 820, height: 70))
            try? await Task.sleep(for: .milliseconds(900))
            capture("closed")
            UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
            NSApp.terminate(nil)
        }
    }

    private func capture(_ name: String) {
        guard let view = window?.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
        print("wrote \(name).png \(rep.pixelsWide)x\(rep.pixelsHigh)")
    }

    private func seed() {
        nowPlaying.demo(TrackInfo(player: .spotify, playing: true, title: "Midnight City", artist: "M83",
                                  album: "Hurry Up, We're Dreaming", artURL: "", position: 83, duration: 243),
                        artwork: Self.artwork())
        system.demo(SystemStats(cpu: 23, gpu: 12, ram: 61, disk: 48, socTemp: 47, ssdTemp: 38,
                                batteryTemp: 31, batteryLevel: 86, charging: false))

        let files = FileManager.default.temporaryDirectory.appendingPathComponent("freenotch-shelf-demo")
        try? FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        shelf.clear()
        for name in ["Invoice-2026.pdf", "mockup-v3.png", "release-notes.md", "build.zip", "deck.key"] {
            let url = files.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: Data())
            shelf.add(url)
        }

        let h: TimeInterval = 3600, d: TimeInterval = 86400
        usage.demo(
            claude: ProviderUsage(windows: [
                UsageWindow(id: "five_hour", label: "Session (5 h)", percent: 42, resetsAt: Date().addingTimeInterval(2.4 * h)),
                UsageWindow(id: "seven_day", label: "Weekly", percent: 18, resetsAt: Date().addingTimeInterval(4.2 * d)),
            ], status: .ok, plan: "max"),
            codex: ProviderUsage(windows: [
                UsageWindow(id: "primary_window", label: "Session (5 h)", percent: 76, resetsAt: Date().addingTimeInterval(1.1 * h)),
                UsageWindow(id: "secondary_window", label: "Weekly", percent: 33, resetsAt: Date().addingTimeInterval(5.6 * d)),
            ], status: .ok, plan: "plus"))
        var s = CostSummary()
        s.daily = (0..<30).map { (i: Int) -> Double in
            let wave: Double = 5 * sin(Double(i) / 3)
            let spike: Double = i % 7 == 0 ? 9 : 0
            return max(0, 6 + wave + spike)
        }
        s.today = s.daily.last ?? 0
        s.last7 = s.daily.suffix(7).reduce(0, +)
        s.last30 = s.daily.reduce(0, +)
        s.models = [
            ModelCost(id: "claude-opus-4", provider: .claude, usd: s.last30 * 0.62, tokens: 48_000_000),
            ModelCost(id: "claude-sonnet-4", provider: .claude, usd: s.last30 * 0.27, tokens: 61_000_000),
            ModelCost(id: "gpt-5-codex", provider: .codex, usd: s.last30 * 0.11, tokens: 12_000_000),
        ]
        s.hasData = true
        costs.demo(s)

        timers.demoPomodoro()
        let m: TimeInterval = 60
        clipboard.demo([
            ("git push origin feature/clipboard-history", 40 * m / 60, true),
            ("https://github.com/fraaancesco/FreeNotch", 3 * m, false),
            ("lsof -i :3000 | awk 'NR>1 {print $2}' | xargs kill", 12 * m, false),
            ("SELECT id, email FROM users WHERE created_at > now() - interval '7 days';", 35 * m, false),
            ("brew install --cask iterm2", 2 * h, false),
            ("Meeting moved to Thursday 15:00, same link", 5 * h, false),
        ])
    }

    private static func artwork() -> NSImage {
        NSImage(size: NSSize(width: 256, height: 256), flipped: false) { r in
            NSGradient(colors: [NSColor(red: 0.95, green: 0.35, blue: 0.55, alpha: 1),
                                NSColor(red: 0.35, green: 0.2, blue: 0.75, alpha: 1),
                                NSColor(red: 0.1, green: 0.1, blue: 0.3, alpha: 1)])?
                .draw(in: r, angle: -60)
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: NSRect(x: 150, y: 150, width: 46, height: 46)).fill()
            return true
        }
    }
}

/// A desktop-like backdrop so the black notch stands out in the README.
private struct ShotStage: View {
    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.18, green: 0.22, blue: 0.36),
                                    Color(red: 0.42, green: 0.3, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            NotchRootView()
        }
    }
}
#endif
