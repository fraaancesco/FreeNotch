import AppKit
import Darwin
import IOKit
import IOKit.ps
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
    var batteryLevel: Double?
    var charging = false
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
        (s.batteryLevel, s.charging) = battery()
        return s
    }

    private func battery() -> (Double?, Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return (nil, false) }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int,
                  let maxCap = d[kIOPSMaxCapacityKey] as? Int, maxCap > 0 else { continue }
            let onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            return (Double(cur) / Double(maxCap) * 100, onAC && ((d[kIOPSIsChargingKey] as? Bool) ?? false))
        }
        return (nil, false)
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
    private enum Kind { case soc, ssd, battery }
    private var sensors: [(AnyObject, Kind)]?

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
        guard let copyEvent, let floatValue, let sensors = sensorList() else { return (nil, nil, nil) }
        var soc: Double?, ssd: Double?, battery: Double?
        for (service, kind) in sensors {
            guard let event = copyEvent(service, kTemperature, 0, 0)?.takeRetainedValue() else { continue }
            let value = floatValue(event, Int32(kTemperature << 16))
            guard value > 0, value < 130 else { continue }
            switch kind {
            case .soc: soc = max(soc ?? 0, value)
            case .ssd: ssd = max(ssd ?? 0, value)
            case .battery: battery = max(battery ?? 0, value)
            }
        }
        return (soc, ssd, battery)
    }

    private func sensorList() -> [(AnyObject, Kind)]? {
        if let sensors { return sensors }
        guard let client, let copyServices, let copyProperty,
              let list = copyServices(client)?.takeRetainedValue() as? [AnyObject] else { return nil }
        var out: [(AnyObject, Kind)] = []
        for service in list {
            guard let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String else { continue }
            let lower = name.lowercased()
            if lower.contains("tdie") || lower.contains("tp") && lower.contains("soc") {
                out.append((service, .soc))
            } else if lower.contains("nand") {
                out.append((service, .ssd))
            } else if lower.contains("battery") {
                out.append((service, .battery))
            }
        }
        sensors = out
        return out
    }
}

@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var stats = SystemStats()
    private let sampler = SystemSampler()
    private let queue = DispatchQueue(label: "freenotch.system", qos: .utility)
    private var timer: Timer?
    /// Screenshot mode: keep the demo values instead of sampling.
    var frozen = false

    /// Samples only while the Home tab is visible.
    func start() {
        guard timer == nil, !frozen else { return }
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

/// Terminal-style control panel: monochrome glyph launchers and segmented meters.
struct ControlPanelView: View {
    @EnvironmentObject var system: SystemMonitor

    private let launchers: [(title: String, symbol: String, ids: [String])] = [
        ("term", "apple.terminal", ["com.googlecode.iterm2", "com.apple.Terminal"]),
        ("activity", "chart.bar.xaxis", ["com.apple.ActivityMonitor"]),
        ("files", "folder", ["com.apple.finder"]),
        ("system", "gearshape", ["com.apple.systempreferences"]),
    ]

    var body: some View {
        let s = system.stats
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(launchers, id: \.title) {
                    GlyphLauncher(title: $0.title, symbol: $0.symbol, bundleIDs: $0.ids)
                }
            }
            // Rows share the remaining height evenly, so the card has no empty bottom.
            VStack(spacing: 0) {
                MeterRow(symbol: "cpu", label: "CPU", value: s.cpu, temp: s.socTemp, tempHelp: "Chip temperature")
                MeterRow(symbol: "display", label: "GPU", value: s.gpu)
                MeterRow(symbol: "memorychip", label: "RAM", value: s.ram)
                MeterRow(symbol: "internaldrive", label: "SSD", value: s.disk, temp: s.ssdTemp,
                         tempHelp: "SSD temperature")
                    .help("Disk space used")
                MeterRow(symbol: batterySymbol(s), label: "BAT", value: s.batteryLevel, temp: s.batteryTemp,
                         tempHelp: "Battery temperature", battery: true, charging: s.charging)
                    .help(s.charging ? "Charging" : "Battery level")
            }
            .frame(maxHeight: .infinity)
        }
        .padding(10)
        .frame(maxHeight: .infinity)
        .card()
        .onAppear { system.start() }
        .onDisappear { system.stop() }
    }

    private func batterySymbol(_ s: SystemStats) -> String {
        if s.charging { return "battery.100percent.bolt" }
        let l = s.batteryLevel ?? 100
        return l > 85 ? "battery.100percent" : l > 60 ? "battery.75percent" : l > 35 ? "battery.50percent"
             : l > 12 ? "battery.25percent" : "battery.0percent"
    }
}

struct GlyphLauncher: View {
    let title: String
    let symbol: String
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
                Image(systemName: symbol).font(.system(size: 14, weight: .regular))
                    .frame(height: 18)
                Text(title).font(.system(size: 9, design: .monospaced)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlyphButtonStyle())
        .disabled(url == nil)
        .help(url.map { "Open \($0.deletingPathExtension().lastPathComponent)" } ?? "App not found")
        .accessibilityLabel(url.map { "Open \($0.deletingPathExtension().lastPathComponent)" } ?? title)
    }
}

struct GlyphButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.white.opacity(hovering ? 1 : 0.75))
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(configuration.isPressed ? 0.16 : (hovering ? 0.1 : 0.04))))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
            .onHover { hovering = $0 }
    }
}

/// One htop-style line: glyph, label, segmented bar, percentage and an optional temperature.
struct MeterRow: View {
    let symbol: String
    let label: String
    let value: Double?
    var temp: Double? = nil
    var tempHelp = ""
    var battery = false
    var charging = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(charging ? Color.green : Color.white.opacity(0.7))
                .frame(width: 18)
            Text(label).frame(width: 26, alignment: .leading).foregroundStyle(Color.white.opacity(0.6))
            SegmentBar(value: value, color: barColor)
            Text(value.map { "\(Int($0.rounded()))%" } ?? "–")
                .frame(width: 32, alignment: .trailing)
            HStack(spacing: 2) {
                if let temp {
                    Image(systemName: "thermometer.medium").font(.system(size: 8))
                    Text("\(Int(temp.rounded()))°")
                }
            }
            .foregroundStyle(tempColor)
            .frame(width: 34, alignment: .trailing)
            .help(tempHelp)
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(Color.white.opacity(0.9))
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(value.map { "\(Int($0.rounded())) percent" } ?? "unavailable")"
                            + (temp.map { ", \(Int($0.rounded())) degrees" } ?? ""))
    }

    private var barColor: Color {
        guard let value else { return .clear }
        if battery {
            if charging { return .green }
            return value <= 10 ? .red : value <= 20 ? .orange : Color.white.opacity(0.85)
        }
        return value >= 90 ? .red : value >= 75 ? .orange : Color.white.opacity(0.85)
    }

    private var tempColor: Color {
        guard let temp else { return .secondary }
        let (warn, critical): (Double, Double) = battery ? (40, 45) : label == "SSD" ? (60, 70) : (80, 95)
        return temp >= critical ? .red : temp >= warn ? .orange : Color.white.opacity(0.5)
    }
}

struct SegmentBar: View {
    let value: Double?
    let color: Color
    private let segments = 20

    var body: some View {
        let lit = Int(((value ?? 0) / 100 * Double(segments)).rounded())
        HStack(spacing: 1.5) {
            ForEach(0..<segments, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < lit ? color : Color.white.opacity(0.1))
            }
        }
        .frame(height: 10)
        .animation(.easeOut(duration: 0.3), value: lit)
    }
}

#if DEBUG
extension SystemMonitor {
    func demo(_ s: SystemStats) {
        frozen = true
        stats = s
    }
}
#endif
