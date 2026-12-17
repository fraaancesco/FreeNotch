import AppKit
import SwiftUI

// MARK: - Shared styles

extension View {
    /// The one card look used across all tabs.
    func card() -> some View {
        background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}

struct NotchButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(prominent ? 0.9 : (configuration.isPressed ? 0.2 : 0.1))))
            .foregroundStyle(prominent ? Color.black : Color.white)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
    }
}

// MARK: - Shape

/// Notch outline: concave "ears" at the top that blend into the menu bar, rounded bottom corners.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + topRadius, y: r.minY + topRadius),
                       control: CGPoint(x: r.minX + topRadius, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + topRadius, y: r.maxY - bottomRadius))
        p.addQuadCurve(to: CGPoint(x: r.minX + topRadius + bottomRadius, y: r.maxY),
                       control: CGPoint(x: r.minX + topRadius, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - topRadius - bottomRadius, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - topRadius, y: r.maxY - bottomRadius),
                       control: CGPoint(x: r.maxX - topRadius, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - topRadius, y: r.minY + topRadius))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY),
                       control: CGPoint(x: r.maxX - topRadius, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Root

struct NotchRootView: View {
    @EnvironmentObject var vm: NotchViewModel

    var body: some View {
        let size = vm.currentSize
        let tr = vm.topRadius
        let shape = NotchShape(topRadius: tr, bottomRadius: vm.bottomRadius)

        ZStack(alignment: .top) {
            Color.black
            if vm.isOpen {
                OpenContent()
                    .padding(.horizontal, tr)
                    .transition(.asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.22).delay(0.1)),
                        removal: .opacity.animation(.easeIn(duration: 0.08))))
            } else if vm.live != nil {
                LiveActivityView()
                    .padding(.horizontal, tr + 9)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width + tr * 2, height: size.height)
        .clipShape(shape)
        .opacity(vm.hasPhysicalNotch || vm.isOpen || vm.live != nil ? 1 : 0)
        .shadow(color: .black.opacity(vm.isOpen ? 0.45 : 0), radius: 14, y: 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }
}

struct OpenContent: View {
    @EnvironmentObject var vm: NotchViewModel

    var body: some View {
        VStack(spacing: 10) {
            HeaderView()
                .frame(height: vm.notchSize.height)
            Group {
                switch vm.tab {
                case .home: HomeView()
                case .shelf: ShelfView()
                case .agents: AgentsView()
                case .tools: ToolsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 16)
    }
}

/// Tabs on the left of the notch, date and time on the right.
struct HeaderView: View {
    @EnvironmentObject var vm: NotchViewModel

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(NotchTab.allCases) { tab in tabButton(tab) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: vm.notchSize.width + 16)
            TimelineView(.everyMinute) { context in
                HStack(spacing: 8) {
                    Text(context.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                    Text(context.date, format: .dateTime.hour().minute()).monospacedDigit()
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.75))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func tabButton(_ tab: NotchTab) -> some View {
        let selected = vm.tab == tab
        return Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) { vm.tab = tab }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: tab.symbol).font(.system(size: 11, weight: .medium))
                if selected { Text(tab.title).font(.system(size: 11, weight: .medium)).lineLimit(1) }
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(Color.white.opacity(selected ? 0.16 : 0)))
            .foregroundStyle(Color.white.opacity(selected ? 1 : 0.55))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(tab.title)
        .accessibilityLabel(tab.title)
    }
}

// MARK: - Home

struct HomeView: View {
    var body: some View {
        HStack(spacing: 12) {
            NowPlayingView()
                .frame(maxWidth: .infinity, alignment: .leading)
            HomeSideCard()
                .frame(width: 220)
        }
    }
}

/// Glance at the agents limits and the running timer, without leaving Home.
struct HomeSideCard: View {
    @EnvironmentObject var vm: NotchViewModel
    @EnvironmentObject var usage: UsageManager
    @EnvironmentObject var timers: TimerStore
    @EnvironmentObject var todos: TodoStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { vm.tab = .agents } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Claude").font(.system(size: 11, weight: .semibold))
                    if usage.claude.windows.isEmpty {
                        Text(statusText(usage.claude)).font(.system(size: 10)).foregroundStyle(.secondary)
                    } else {
                        ForEach(usage.claude.windows.prefix(2)) { MiniUsageRow(window: $0) }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Apri Agenti")

            Divider().overlay(Color.white.opacity(0.1))

            Button { vm.tab = .tools } label: {
                HStack {
                    Image(systemName: "timer").font(.system(size: 11))
                    TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                        Text(timers.isRunning ? timers.display(at: ctx.date) : "Nessun timer attivo")
                            .monospacedDigit()
                    }
                    Spacer()
                    let open = todos.items.filter { !$0.done }.count
                    Image(systemName: "checklist").font(.system(size: 11))
                    Text(open, format: .number).monospacedDigit()
                }
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.75))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Apri Strumenti")
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
    }

    private func statusText(_ u: ProviderUsage) -> String {
        switch u.status {
        case .disconnected: return "Non collegato"
        case let .failed(m): return m
        default: return "Caricamento…"
        }
    }
}

struct MiniUsageRow: View {
    let window: UsageWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(window.label)
                Spacer()
                Text((window.percent / 100).formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
            }
            .font(.system(size: 10))
            .foregroundStyle(Color.white.opacity(0.75))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.15))
                    Capsule().fill(window.percent >= 90 ? Color.red : window.percent >= 75 ? .orange : .white.opacity(0.9))
                        .frame(width: max(3, g.size.width * window.percent / 100))
                }
            }
            .frame(height: 4)
        }
    }
}

// MARK: - Closed notch live activity

struct LiveActivityView: View {
    @EnvironmentObject var vm: NotchViewModel
    @EnvironmentObject var np: NowPlaying
    @EnvironmentObject var timers: TimerStore

    var body: some View {
        let side = vm.notchSize.height - 10
        HStack {
            switch vm.live {
            case .timer:
                Image(systemName: "timer").font(.system(size: 13, weight: .medium)).foregroundStyle(.orange)
                Spacer()
                TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                    Text(timers.display(at: ctx.date))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.orange)
                }
            default:
                ArtworkView(image: np.artwork, size: side, radius: 5)
                Spacer()
                AudioBars()
            }
        }
        .frame(height: vm.notchSize.height)
    }
}

// MARK: - Media

struct ArtworkView: View {
    let image: NSImage?
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color.white.opacity(0.12)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.4))
                        .foregroundStyle(Color.white.opacity(0.6))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct AudioBars: View {
    @State private var animate = false
    private let low: [CGFloat] = [4, 10, 5, 8]
    private let high: [CGFloat] = [13, 5, 14, 9]
    private let speed: [Double] = [0.45, 0.35, 0.5, 0.4]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { i in
                Capsule()
                    .fill(Color.white)
                    .frame(width: 3, height: animate ? high[i] : low[i])
                    .animation(.easeInOut(duration: speed[i]).repeatForever(autoreverses: true), value: animate)
            }
        }
        .frame(height: 14)
        .onAppear { animate = true }
    }
}

struct NowPlayingView: View {
    @EnvironmentObject var np: NowPlaying

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(image: np.artwork, size: 110, radius: 14)
                .scaleEffect(np.isPlaying ? 1 : 0.94)
                .animation(.spring(response: 0.35), value: np.isPlaying)
                .onTapGesture { np.openPlayer() }
                .help("Apri il player")

            VStack(alignment: .leading, spacing: 6) {
                Text(np.track?.title ?? "Niente in riproduzione")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(np.track?.artist ?? "Avvia Musica o Spotify")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                ProgressBar()
                HStack(spacing: 26) {
                    control("backward.fill", size: 15, label: "Brano precedente") { np.send("previous track") }
                    control(np.isPlaying ? "pause.fill" : "play.fill", size: 22,
                            label: np.isPlaying ? "Pausa" : "Riproduci") { np.send("playpause") }
                    control("forward.fill", size: 15, label: "Brano successivo") { np.send("next track") }
                }
                .frame(maxWidth: .infinity)
                .disabled(np.track == nil)
                .opacity(np.track == nil ? 0.4 : 1)
            }
            .foregroundStyle(Color.white)
        }
    }

    private func control(_ symbol: String, size: CGFloat, label: String,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct ProgressBar: View {
    @EnvironmentObject var np: NowPlaying

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = np.track?.duration ?? 0
            let elapsed = np.isPlaying ? context.date.timeIntervalSince(np.stamp) : 0
            let position = min(duration, (np.track?.position ?? 0) + elapsed)
            let fraction = duration > 0 ? position / duration : 0

            VStack(spacing: 3) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18))
                        Capsule().fill(Color.white.opacity(0.9))
                            .frame(width: max(0, g.size.width * fraction))
                    }
                }
                .frame(height: 4)
                HStack {
                    Text(format(position))
                    Spacer()
                    Text("-" + format(duration - position))
                }
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    private func format(_ seconds: Double) -> String {
        let t = Int(max(0, seconds))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
