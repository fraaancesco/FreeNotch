import AppKit
import Darwin
import IOKit
import SwiftUI

// MARK: - Sampling

struct SystemStats: Equatable {
    var cpu: Double?
    var gpu: Double?
    var ram: Double?
    var disk: Double?
    var socTemp: Double?
    var ssdTemp: Double?
    var batteryTemp: Double?
}

/// Reads CPU, GPU, memory, disk and temperatures. Runs on its own queue, never on the main thread.
final class SystemSampler: @unchecked Sendable {
    private var prevTicks: (busy: UInt64, total: UInt64)?
    private lazy var thermal = ThermalReader()

    func sample() -> SystemStats {
        var s = SystemStats()
        s.cpu = cpu()
        s.gpu = gpu()
        s.ram = ram()
        s.disk = disk()
        let temps = thermal.read()
        s.socTemp = temps.soc
        s.ssdTemp = temps.ssd
        s.batteryTemp = temps.battery
        return s
    }

    private func cpu() -> Double? {
        var load = host_cpu_load_info()
        var size = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let t = load.cpu_ticks
        let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)
        let total = busy + UInt64(t.2)
        defer { prevTicks = (busy, total) }
        guard let prev = prevTicks, total > prev.total else { return nil }
        return Double(busy - prev.busy) / Double(total - prev.total) * 100
    }

    private func gpu() -> Double? {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iter) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iter) }
        var best: Double?
        while case let service = IOIteratorNext(iter), service != 0 {
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString,
                                                               kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                  let value = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            best = max(best ?? 0, value)
        }
        return best
    }

    /// Like Activity Monitor's "memory used": app memory + wired + compressed.
    private func ram() -> Double? {
        var vm = vm_statistics64()
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let page = Double(getpagesize())
        let app = Double(vm.internal_page_count) - Double(vm.purgeable_count)
        let used = (app + Double(vm.wire_count) + Double(vm.compressor_page_count)) * page
        return min(100, used / Double(ProcessInfo.processInfo.physicalMemory) * 100)
    }

    private func disk() -> Double? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity, total > 0,
              let free = v.volumeAvailableCapacityForImportantUsage else { return nil }
        return (1 - Double(free) / Double(total)) * 100
    }
}

/// Apple Silicon temperature sensors through the IOHID event system (no special permission needed).
final class ThermalReader {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias MatchFn = @convention(c) (AnyObject, CFDictionary) -> Void
    private typealias ServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias PropFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias EventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias FloatFn = @convention(c) (AnyObject, Int32) -> Double

    private let kTemperature: Int64 = 15
    private var client: AnyObject?
    private var copyServices: ServicesFn?
    private var copyProperty: PropFn?
    private var copyEvent: EventFn?
    private var floatValue: FloatFn?

    init() {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let create = dlsym(h, "IOHIDEventSystemClientCreate"),
              let match = dlsym(h, "IOHIDEventSystemClientSetMatching"),
              let services = dlsym(h, "IOHIDEventSystemClientCopyServices"),
              let prop = dlsym(h, "IOHIDServiceClientCopyProperty"),
              let event = dlsym(h, "IOHIDServiceClientCopyEvent"),
              let float = dlsym(h, "IOHIDEventGetFloatValue") else { return }
        guard let c = unsafeBitCast(create, to: CreateFn.self)(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        unsafeBitCast(match, to: MatchFn.self)(c, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        client = c
        copyServices = unsafeBitCast(services, to: ServicesFn.self)
        copyProperty = unsafeBitCast(prop, to: PropFn.self)
        copyEvent = unsafeBitCast(event, to: EventFn.self)
        floatValue = unsafeBitCast(float, to: FloatFn.self)
    }

    func read() -> (soc: Double?, ssd: Double?, battery: Double?) {
        guard let client, let copyServices, let copyProperty, let copyEvent, let floatValue,
              let list = copyServices(client)?.takeRetainedValue() as? [AnyObject] else { return (nil, nil, nil) }
        var soc: Double?, ssd: Double?, battery: Double?
        for service in list {
            guard let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String,
                  let event = copyEvent(service, kTemperature, 0, 0)?.takeRetainedValue() else { continue }
            let value = floatValue(event, Int32(kTemperature << 16))
            guard value > 0, value < 130 else { continue }
            let lower = name.lowercased()
            if lower.contains("tdie") || lower.contains("tp") && lower.contains("soc") {
                soc = max(soc ?? 0, value)
            } else if lower.contains("nand") {
                ssd = max(ssd ?? 0, value)
            } else if lower.contains("battery") {
                battery = max(battery ?? 0, value)
            }
        }
        return (soc, ssd, battery)
    }
}

@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var stats = SystemStats()
    private let sampler = SystemSampler()
    private let queue = DispatchQueue(label: "freenotch.system", qos: .utility)
    private var timer: Timer?

    /// Samples only while the Home tab is visible.
    func start() {
        guard timer == nil else { return }
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func sample() {
        let sampler = sampler
        queue.async { [weak self] in
            let s = sampler.sample()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, s != self.stats else { return }
                    var merged = s
                    // The first CPU reading needs a previous sample; keep the old value meanwhile.
                    if merged.cpu == nil { merged.cpu = self.stats.cpu }
                    self.stats = merged
                }
            }
        }
    }
}

// MARK: - Views

struct ControlPanelView: View {
    @EnvironmentObject var system: SystemMonitor

    private var launchers: [(title: String, ids: [String])] {
        [
            ("Terminale", ["com.googlecode.iterm2", "com.apple.Terminal"]),
            ("Attività", ["com.apple.ActivityMonitor"]),
            ("Finder", ["com.apple.finder"]),
            ("Impostazioni", ["com.apple.systempreferences"]),
        ]
    }

    var body: some View {
        let s = system.stats
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(launchers, id: \.title) { AppLauncherButton(title: $0.title, bundleIDs: $0.ids) }
            }
            Divider().overlay(Color.white.opacity(0.1))
            HStack(spacing: 0) {
                StatGauge(label: "CPU", value: s.cpu, text: percent(s.cpu))
                StatGauge(label: "GPU", value: s.gpu, text: percent(s.gpu))
                StatGauge(label: "RAM", value: s.ram, text: percent(s.ram))
                StatGauge(label: "Disco", value: s.disk, text: percent(s.disk))
                StatGauge(label: "Temp", value: s.socTemp.map { min(100, $0) },
                          text: celsius(s.socTemp), warn: 80, critical: 95)
                    .help("Temperatura del chip")
            }
            Text("SSD \(celsius(s.ssdTemp)) · Batteria \(celsius(s.batteryTemp))")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
        .onAppear { system.start() }
        .onDisappear { system.stop() }
    }

    private func percent(_ v: Double?) -> String {
        v.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0))) } ?? "–"
    }

    private func celsius(_ v: Double?) -> String {
        v.map { "\(Int($0.rounded()))°" } ?? "–"
    }
}

struct AppLauncherButton: View {
    let title: String
    let bundleIDs: [String]

    private var appURL: URL? {
        bundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }

    var body: some View {
        let url = appURL
        Button {
            guard let url else { return }
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        } label: {
            VStack(spacing: 3) {
                if let url {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable().frame(width: 30, height: 30)
                } else {
                    Image(systemName: "app.dashed").font(.system(size: 22)).frame(width: 30, height: 30)
                }
                Text(title).font(.system(size: 9)).lineLimit(1)
                    .foregroundStyle(Color.white.opacity(0.75))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(LauncherButtonStyle())
        .disabled(url == nil)
        .help(url.map { "Apri \($0.deletingPathExtension().lastPathComponent)" } ?? "App non trovata")
        .accessibilityLabel("Apri \(title)")
    }
}

struct LauncherButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(configuration.isPressed ? 0.16 : (hovering ? 0.08 : 0))))
            .onHover { hovering = $0 }
    }
}

struct StatGauge: View {
    let label: String
    let value: Double?
    let text: String
    var warn: Double = 75
    var critical: Double = 90

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 4)
                Circle()
                    .trim(from: 0, to: (value ?? 0) / 100)
                    .stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.4), value: value)
                Text(text)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
            }
            .frame(width: 42, height: 42)
            Text(label).font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(text)")
    }

    private var color: Color {
        guard let value else { return .clear }
        return value >= critical ? .red : value >= warn ? .orange : Color.white.opacity(0.9)
    }
}
