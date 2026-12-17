import AppKit
import SwiftUI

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
            } else if vm.live {
                LiveActivityView()
                    .padding(.horizontal, tr + 9)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width + tr * 2, height: size.height)
        .clipShape(shape)
        .opacity(vm.hasPhysicalNotch || vm.isOpen || vm.live ? 1 : 0)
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
            HStack(spacing: 16) {
                NowPlayingView()
                    .frame(maxWidth: .infinity, alignment: .leading)
                ShelfView()
                    .frame(width: 250)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 18)
    }
}

struct HeaderView: View {
    @EnvironmentObject var vm: NotchViewModel

    var body: some View {
        TimelineView(.everyMinute) { context in
            HStack {
                Text(context.date, format: .dateTime.weekday(.wide).day().month(.wide))
                Spacer(minLength: vm.notchSize.width + 20)
                Text(context.date, format: .dateTime.hour().minute())
                    .monospacedDigit()
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.8))
        }
    }
}

struct LiveActivityView: View {
    @EnvironmentObject var vm: NotchViewModel
    @EnvironmentObject var np: NowPlaying

    var body: some View {
        let side = vm.notchSize.height - 10
        HStack {
            ArtworkView(image: np.artwork, size: side, radius: 5)
            Spacer()
            AudioBars()
        }
        .frame(height: vm.notchSize.height)
    }
}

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
            ArtworkView(image: np.artwork, size: 100, radius: 14)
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
