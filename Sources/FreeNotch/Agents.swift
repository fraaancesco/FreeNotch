import AppKit
import SwiftUI

// MARK: - Models

enum AgentProvider: String, Sendable { case claude, codex }

struct UsageWindow: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let percent: Double
    let resetsAt: Date?
}

enum UsageStatus: Equatable {
    case idle, loading, ok
    case disconnected(String)
    case failed(String)
}

struct ProviderUsage: Equatable {
    var windows: [UsageWindow] = []
    var status: UsageStatus = .idle
    var plan: String?
}

enum FetchResult: Sendable {
    case ok([UsageWindow], plan: String?)
    case disconnected(String)
    case failed(String, retryAfter: TimeInterval? = nil)
}

enum AgentDates {
    static func parse(_ value: Any?) -> Date? {
        if let n = value as? NSNumber {
            let v = n.doubleValue
            return Date(timeIntervalSince1970: v > 1e12 ? v / 1000 : v)
        }
        guard let s = value as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func number(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }
}

// MARK: - Usage limits

/// Claude: OAuth token from the Keychain → api.anthropic.com/api/oauth/usage.
/// Codex: ~/.codex/auth.json → chatgpt.com/backend-api/wham/usage.
@MainActor
final class UsageManager: ObservableObject {
    @Published private(set) var claude = ProviderUsage()
    @Published private(set) var codex = ProviderUsage()
    private var lastAttempt: [AgentProvider: Date] = [:]
    private var retryAt: [AgentProvider: Date] = [:]
    private var inFlight: Set<AgentProvider> = []
    private var timer: Timer?
    private static let staleAfter: TimeInterval = 60

    /// Polls while the Agents tab is on screen.
    func startPolling() {
        refreshIfStale()
        guard timer == nil else { return }
        let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshIfStale() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    func refreshIfStale() {
        for p in [AgentProvider.claude, .codex] {
            if let last = lastAttempt[p], Date().timeIntervalSince(last) < Self.staleAfter { continue }
            refresh(p)
        }
    }

    func refreshAll() {
        refresh(.claude)
        refresh(.codex)
    }

    private static func keyPath(_ p: AgentProvider) -> ReferenceWritableKeyPath<UsageManager, ProviderUsage> {
        p == .claude ? \.claude : \.codex
    }

    private func refresh(_ p: AgentProvider) {
        guard !inFlight.contains(p) else { return }
        if let until = retryAt[p], until > Date() { return }
        inFlight.insert(p)
        lastAttempt[p] = Date()
        let keyPath = Self.keyPath(p)
        if self[keyPath: keyPath].windows.isEmpty { self[keyPath: keyPath].status = .loading }
        Task {
            let result = p == .claude ? await UsageFetcher.fetchClaude() : await UsageFetcher.fetchCodex()
            inFlight.remove(p)
            apply(result, to: p)
        }
    }

    private func apply(_ result: FetchResult, to p: AgentProvider) {
        let keyPath = Self.keyPath(p)
        var usage = self[keyPath: keyPath]
        switch result {
        case let .ok(windows, plan):
            retryAt[p] = nil
            usage.windows = windows
            usage.plan = plan
            usage.status = .ok
        case let .disconnected(message):
            usage.windows = []
            usage.plan = nil
            usage.status = .disconnected(message)
        case let .failed(message, retryAfter):
            retryAt[p] = retryAfter.map { Date().addingTimeInterval($0) }
            usage.status = .failed(message)
        }
        self[keyPath: keyPath] = usage
    }
}

enum UsageFetcher {
    static func fetchClaude() async -> FetchResult {
        guard let credentials = readClaudeCredentials() else {
            return .disconnected("Open Claude Code in a terminal and sign in.")
        }
        guard let url = URL(string: "https://api.anthropic.com/api/oauth/usage") else { return .failed("Invalid URL") }
        let (code, obj, retryAfter) = await get(url, headers: [
            "Authorization": "Bearer \(credentials.token)",
            "anthropic-beta": "oauth-2025-04-20",
            "User-Agent": "claude-code/2.1.0",
        ])
        guard code == 200, let obj else { return failure(code, app: "Claude Code", retryAfter: retryAfter) }

        var windows: [UsageWindow] = []
        func append(_ key: String, _ label: String) {
            guard let w = obj[key] as? [String: Any] else { return }
            let pct = AgentDates.number(w["utilization"] ?? w["percent"]) ?? 0
            windows.append(UsageWindow(id: key, label: label, percent: min(max(pct, 0), 100),
                                       resetsAt: AgentDates.parse(w["resets_at"])))
        }
        append("five_hour", "Session (5 h)")
        append("seven_day", "Weekly")
        append("seven_day_opus", "Weekly · Opus")
        append("seven_day_sonnet", "Weekly · Sonnet")
        if let limits = obj["limits"] as? [[String: Any]] {
            for (i, limit) in limits.enumerated() where (limit["kind"] as? String) == "weekly_scoped" {
                let scope = (limit["scope"] as? [String: Any])?["model"] as? [String: Any]
                let label = "Weekly · " + ((scope?["display_name"] as? String) ?? "model")
                guard !windows.contains(where: { $0.label == label }) else { continue }
                let pct = AgentDates.number(limit["percent"] ?? limit["utilization"]) ?? 0
                windows.append(UsageWindow(id: "limit-\(i)", label: label, percent: min(max(pct, 0), 100),
                                           resetsAt: AgentDates.parse(limit["resets_at"])))
            }
        }
        return .ok(windows, plan: credentials.plan)
    }

    static func fetchCodex() async -> FetchResult {
        let path = NSHomeDirectory() + "/.codex/auth.json"
        guard let data = FileManager.default.contents(atPath: path),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .disconnected("Install Codex and run codex login in a terminal.")
        }
        let tokens = (obj["tokens"] as? [String: Any]) ?? obj
        guard let token = tokens["access_token"] as? String, !token.isEmpty else {
            return .disconnected("Run codex login with your ChatGPT account.")
        }
        if let exp = jwtExpiry(token), exp < Date() {
            return .failed("Token expired: open Codex once to renew it.")
        }
        guard let url = URL(string: "https://chatgpt.com/backend-api/wham/usage") else { return .failed("Invalid URL") }
        var headers = ["Authorization": "Bearer \(token)", "User-Agent": "codex-cli"]
        if let account = (tokens["account_id"] as? String) ?? (obj["account_id"] as? String) {
            headers["ChatGPT-Account-Id"] = account
        }
        let (code, response, retryAfter) = await get(url, headers: headers)
        guard code == 200, let response else { return failure(code, app: "Codex", retryAfter: retryAfter) }

        let rate = (response["rate_limit"] as? [String: Any]) ?? (response["rate_limits"] as? [String: Any])
        var windows: [UsageWindow] = []
        func append(_ key: String, _ label: String) {
            guard let w = rate?[key] as? [String: Any] else { return }
            let pct = AgentDates.number(w["used_percent"] ?? w["percent_used"] ?? w["utilization"]) ?? 0
            var resets = AgentDates.parse(w["resets_at"] ?? w["reset_at"])
            if resets == nil, let secs = AgentDates.number(w["reset_after_seconds"] ?? w["resets_in_seconds"]) {
                resets = Date().addingTimeInterval(secs)
            }
            windows.append(UsageWindow(id: key, label: label, percent: min(max(pct, 0), 100), resetsAt: resets))
        }
        append("primary_window", "Session (5 h)")
        append("secondary_window", "Weekly")
        return .ok(windows, plan: response["plan_type"] as? String)
    }

    private static func failure(_ code: Int, app: String, retryAfter: TimeInterval?) -> FetchResult {
        switch code {
        case -1: return .failed("Network unreachable.")
        case 401, 403: return .failed("Token rejected: open \(app) to renew it.")
        case 429: return .failed("Rate limited, retrying automatically.", retryAfter: max(retryAfter ?? 60, 30))
        default: return .failed("Server error (HTTP \(code)).")
        }
    }

    private static func get(_ url: URL, headers: [String: String]) async -> (Int, [String: Any]?, TimeInterval?) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return (-1, nil, nil) }
        let http = response as? HTTPURLResponse
        let retryAfter = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
        return (http?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], retryAfter)
    }

    /// Keychain through /usr/bin/security (no ACL prompt), then ~/.claude/.credentials.json.
    private static func readClaudeCredentials() -> (token: String, plan: String?)? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        var raw: Data?
        if (try? process.run()) != nil {
            raw = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus != 0 { raw = nil }
        }
        if raw == nil {
            let base = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
                .map { ($0 as NSString).expandingTildeInPath } ?? NSHomeDirectory() + "/.claude"
            raw = FileManager.default.contents(atPath: base + "/.credentials.json")
        }
        guard let raw, let obj = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { return nil }
        let oauth = (obj["claudeAiOauth"] as? [String: Any]) ?? obj
        guard let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
        return (token, oauth["subscriptionType"] as? String)
    }

    private static func jwtExpiry(_ jwt: String) -> Date? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let exp = AgentDates.number(obj["exp"]) else { return nil }
        return Date(timeIntervalSince1970: exp)
    }
}

// MARK: - Cost estimate from local transcripts

struct ModelCost: Identifiable, Sendable {
    let id: String
    let provider: AgentProvider
    let usd: Double?
    let tokens: Int
}

struct CostSummary: Sendable {
    var today = 0.0
    var last7 = 0.0
    var last30 = 0.0
    var daily: [Double] = Array(repeating: 0, count: 30)
    var models: [ModelCost] = []
    var hasData = false
}

@MainActor
final class CostScanner: ObservableObject {
    @Published private(set) var summary = CostSummary()
    @Published private(set) var scanning = false
    private var prices = CostEngine.fallbackPrices
    private var lastScan: Date?
    private var pricesRequested = false
    private var pendingRescan = false

    func rescanIfStale() {
        guard let lastScan, Date().timeIntervalSince(lastScan) < 60 else { rescan(); return }
    }

    func rescan() {
        if !pricesRequested {
            pricesRequested = true
            loadRemotePrices()
        }
        guard !scanning else { pendingRescan = true; return }
        scanning = true
        lastScan = Date()
        let prices = prices
        Task {
            let result = await Task.detached(priority: .utility) { CostEngine.scan(prices: prices) }.value
            summary = result
            scanning = false
            if pendingRescan { pendingRescan = false; rescan() }
        }
    }

    /// models.dev keeps current API prices; the bundled table is the offline fallback.
    private func loadRemotePrices() {
        Task {
            guard let url = URL(string: "https://models.dev/api.json"),
                  let (data, _) = try? await URLSession.shared.data(from: url) else { return }
            let remote = await Task.detached(priority: .utility) { CostEngine.parseModelsDev(data) }.value
            guard !remote.isEmpty else { return }
            prices.merge(remote) { _, new in new }
            rescan()
        }
    }
}

enum CostEngine {
    struct Tally: Sendable {
        var input = 0, output = 0, cacheRead = 0, cacheWrite = 0
        var total: Int { input + output + cacheRead + cacheWrite }
        mutating func add(_ o: Tally) {
            input += o.input; output += o.output; cacheRead += o.cacheRead; cacheWrite += o.cacheWrite
        }
    }

    /// USD per million tokens.
    struct Price: Sendable {
        var input: Double, output: Double, cacheRead: Double, cacheWrite: Double
        func cost(_ t: Tally) -> Double {
            (Double(t.input) * input + Double(t.output) * output
             + Double(t.cacheRead) * cacheRead + Double(t.cacheWrite) * cacheWrite) / 1_000_000
        }
    }

    static let fallbackPrices: [String: Price] = [
        "claude-opus-5-5": Price(input: 4, output: 20, cacheRead: 0.2, cacheWrite: 5),
        "claude-opus-5": Price(input: 5, output: 25, cacheRead: 0.5, cacheWrite: 6.25),
        "claude-opus-4-5": Price(input: 5, output: 25, cacheRead: 0.5, cacheWrite: 6.25),
        "claude-opus-4-1": Price(input: 15, output: 75, cacheRead: 1.5, cacheWrite: 18.75),
        "claude-opus-4": Price(input: 15, output: 75, cacheRead: 1.5, cacheWrite: 18.75),
        "claude-sonnet-4-5": Price(input: 3, output: 15, cacheRead: 0.3, cacheWrite: 3.75),
        "claude-sonnet-4": Price(input: 3, output: 15, cacheRead: 0.3, cacheWrite: 3.75),
        "claude-haiku-4-5": Price(input: 1, output: 5, cacheRead: 0.1, cacheWrite: 1.25),
        "claude-3-5-haiku": Price(input: 0.8, output: 4, cacheRead: 0.08, cacheWrite: 1),
        "gpt-5-codex": Price(input: 1.25, output: 10, cacheRead: 0.125, cacheWrite: 0),
        "gpt-5-mini": Price(input: 0.25, output: 2, cacheRead: 0.025, cacheWrite: 0),
        "gpt-5": Price(input: 1.25, output: 10, cacheRead: 0.125, cacheWrite: 0),
    ]

    static func parseModelsDev(_ data: Data) -> [String: Price] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        var out: [String: Price] = [:]
        for provider in ["anthropic", "openai"] {
            guard let models = (root[provider] as? [String: Any])?["models"] as? [String: Any] else { continue }
            for (id, value) in models {
                guard let cost = (value as? [String: Any])?["cost"] as? [String: Any],
                      let input = AgentDates.number(cost["input"]),
                      let output = AgentDates.number(cost["output"]) else { continue }
                out[id.lowercased()] = Price(input: input, output: output,
                                             cacheRead: AgentDates.number(cost["cache_read"]) ?? 0,
                                             cacheWrite: AgentDates.number(cost["cache_write"]) ?? 0)
            }
        }
        return out
    }

    static func price(for model: String, in table: [String: Price]) -> Price? {
        var norm = model.lowercased()
        if let slash = norm.lastIndex(of: "/") { norm = String(norm[norm.index(after: slash)...]) }
        if let exact = table[norm] { return exact }
        let key = table.keys.filter { norm.hasPrefix($0) }.max { $0.count < $1.count }
        return key.flatMap { table[$0] }
    }

    static func scan(prices: [String: Price]) -> CostSummary {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        guard let cutoff = cal.date(byAdding: .day, value: -29, to: todayStart) else { return CostSummary() }

        var buckets: [Date: [String: Tally]] = [:]
        var seen = Set<String>()
        func add(_ day: Date, _ provider: AgentProvider, _ model: String, _ t: Tally) {
            buckets[cal.startOfDay(for: day), default: [:]]["\(provider.rawValue)|\(model)", default: Tally()].add(t)
        }

        let home = NSHomeDirectory()
        let claudeBase = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
            .map { ($0 as NSString).expandingTildeInPath } ?? home + "/.claude"
        let roots: [(String, AgentProvider)] = [
            (claudeBase + "/projects", .claude),
            (home + "/.codex/sessions", .codex),
            (home + "/.codex/archived_sessions", .codex),
        ]
        let usageMarker = Data("\"usage\"".utf8)
        let codexMarkers = ["token_count", "turn_context", "session_meta"].map { Data($0.utf8) }

        for (root, provider) in roots {
            for file in jsonlFiles(in: root, newerThan: cutoff) {
                guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
                var codex = CodexState()
                for line in data.split(separator: 0x0A) {
                    switch provider {
                    case .claude:
                        guard line.range(of: usageMarker) != nil,
                              let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                              (obj["type"] as? String) == "assistant",
                              let msg = obj["message"] as? [String: Any],
                              let u = msg["usage"] as? [String: Any],
                              let ts = AgentDates.parse(obj["timestamp"]), ts >= cutoff else { continue }
                        let model = (msg["model"] as? String) ?? "unknown"
                        guard model != "<synthetic>" else { continue }
                        let key = "\(msg["id"] as? String ?? "")|\(obj["requestId"] as? String ?? "")"
                        if key != "|", !seen.insert(key).inserted { continue }
                        add(ts, .claude, model, Tally(input: int(u["input_tokens"]), output: int(u["output_tokens"]),
                                                      cacheRead: int(u["cache_read_input_tokens"]),
                                                      cacheWrite: int(u["cache_creation_input_tokens"])))
                    case .codex:
                        guard codexMarkers.contains(where: { line.range(of: $0) != nil }),
                              let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                              let (ts, tally) = codex.ingest(obj), ts >= cutoff else { continue }
                        add(ts, .codex, codex.model ?? "gpt-5-codex", tally)
                    }
                }
            }
        }

        var summary = CostSummary()
        var perModel: [String: (AgentProvider, Double?, Int)] = [:]
        var perDay: [Date: Double] = [:]
        for (day, models) in buckets {
            for (key, tally) in models {
                let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
                let provider = AgentProvider(rawValue: parts[0]) ?? .claude
                let usd = price(for: parts[1], in: prices)?.cost(tally)
                perDay[day, default: 0] += usd ?? 0
                let prev = perModel[parts[1]] ?? (provider, nil, 0)
                let total: Double? = (prev.1 == nil && usd == nil) ? nil : (prev.1 ?? 0) + (usd ?? 0)
                perModel[parts[1]] = (provider, total, prev.2 + tally.total)
            }
        }
        summary.daily = (0..<30).map { i in
            cal.date(byAdding: .day, value: i - 29, to: todayStart).flatMap { perDay[$0] } ?? 0
        }
        summary.today = summary.daily.last ?? 0
        summary.last7 = summary.daily.suffix(7).reduce(0, +)
        summary.last30 = summary.daily.reduce(0, +)
        summary.models = perModel
            .map { ModelCost(id: $0.key, provider: $0.value.0, usd: $0.value.1, tokens: $0.value.2) }
            .sorted { ($0.usd ?? -1, $0.tokens) > ($1.usd ?? -1, $1.tokens) }
        summary.hasData = !buckets.isEmpty
        return summary
    }

    /// Codex rollouts carry cumulative totals; count the deltas (events are often emitted twice).
    struct CodexState {
        var model: String?
        var prev: (input: Int, cached: Int, output: Int)?

        mutating func ingest(_ obj: [String: Any]) -> (Date, Tally)? {
            let payload = (obj["payload"] as? [String: Any]) ?? [:]
            let type = (obj["type"] as? String) ?? ""
            if type == "turn_context" || type == "session_meta" {
                if let m = payload["model"] as? String, !m.isEmpty { model = m }
                return nil
            }
            guard type == "event_msg", (payload["type"] as? String) == "token_count",
                  let info = payload["info"] as? [String: Any] else { return nil }
            let last = info["last_token_usage"] as? [String: Any]
            var input = 0, cached = 0, output = 0
            if let totals = info["total_token_usage"] as? [String: Any] {
                let cur = (int(totals["input_tokens"]), int(totals["cached_input_tokens"]), int(totals["output_tokens"]))
                defer { prev = cur }
                if let p = prev {
                    let d = (cur.0 - p.input, cur.1 - p.cached, cur.2 - p.output)
                    if d.0 == 0 && d.2 == 0 { return nil }
                    if d.0 < 0 || d.1 < 0 || d.2 < 0 {
                        (input, cached, output) = (int(last?["input_tokens"]), int(last?["cached_input_tokens"]),
                                                   int(last?["output_tokens"]))
                    } else {
                        (input, cached, output) = d
                    }
                } else {
                    (input, cached, output) = cur
                }
            } else if let last {
                (input, cached, output) = (int(last["input_tokens"]), int(last["cached_input_tokens"]),
                                           int(last["output_tokens"]))
            }
            guard input + output > 0, let ts = AgentDates.parse(obj["timestamp"]) else { return nil }
            return (ts, Tally(input: max(0, input - cached), output: output, cacheRead: cached, cacheWrite: 0))
        }
    }

    static func int(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }

    private static func jsonlFiles(in root: String, newerThan cutoff: Date) -> [URL] {
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: root),
                                                     includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        while let url = e.nextObject() as? URL {
            guard url.pathExtension == "jsonl" else { continue }
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if (mtime ?? .distantPast) >= cutoff { out.append(url) }
        }
        return out
    }
}

// MARK: - Views

struct AgentsView: View {
    @EnvironmentObject var usage: UsageManager
    @EnvironmentObject var costs: CostScanner

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 8) {
                ProviderCard(name: "Claude", usage: usage.claude) { usage.refreshAll() }
                ProviderCard(name: "Codex", usage: usage.codex) { usage.refreshAll() }
            }
            .frame(maxWidth: .infinity)
            CostCard()
                .frame(width: 240)
        }
        .onAppear {
            usage.startPolling()
            costs.rescanIfStale()
        }
        .onDisappear { usage.stopPolling() }
    }
}

struct ProviderCard: View {
    let name: String
    let usage: ProviderUsage
    let refresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(name).font(.system(size: 12, weight: .semibold))
                if let plan = usage.plan, !plan.isEmpty {
                    Text(plan.capitalized)
                        .font(.system(size: 9, weight: .medium))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                Spacer()
                if case let .failed(message) = usage.status, !usage.windows.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .help("Data may be out of date: \(message)")
                }
                if usage.status == .loading {
                    ProgressView().controlSize(.mini)
                } else {
                    Button(action: refresh) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .semibold))
                            .frame(width: 18, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.white.opacity(0.55))
                    .help("Refresh")
                    .accessibilityLabel("Refresh \(name) usage")
                }
            }
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    @ViewBuilder private var content: some View {
        switch usage.status {
        case let .disconnected(message):
            VStack(alignment: .leading, spacing: 2) {
                Text("Not connected").font(.system(size: 11, weight: .medium))
                Text(message).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        case let .failed(message) where usage.windows.isEmpty:
            Text(message).font(.system(size: 10)).foregroundStyle(.orange)
        default:
            if usage.windows.isEmpty {
                Text(usage.status == .ok ? "No active limits" : "Loading…")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            } else {
                TimelineView(.everyMinute) { _ in
                    VStack(spacing: 5) {
                        ForEach(usage.windows.prefix(3)) { UsageRow(window: $0) }
                    }
                }
            }
        }
    }
}

struct UsageRow: View {
    let window: UsageWindow

    var body: some View {
        let reset = Self.resetText(window.resetsAt)
        HStack(spacing: 8) {
            Text(window.label)
                .lineLimit(1)
                .frame(width: 100, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.15))
                    Capsule().fill(color).frame(width: max(3, g.size.width * window.percent / 100))
                }
            }
            .frame(height: 5)
            Text((window.percent / 100).formatted(.percent.precision(.fractionLength(0))))
                .monospacedDigit()
                .frame(width: 34, alignment: .trailing)
            Text(reset ?? "")
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .trailing)
        }
        .font(.system(size: 10))
        .help(reset.map { "Resets in \($0)" } ?? "")
    }

    private var color: Color {
        window.percent >= 90 ? .red : window.percent >= 75 ? .orange : Color.white.opacity(0.9)
    }

    static func resetText(_ date: Date?) -> String? {
        guard let date else { return nil }
        let f = DateComponentsFormatter()
        f.unitsStyle = .abbreviated
        f.maximumUnitCount = 2
        f.allowedUnits = [.day, .hour, .minute]
        return f.string(from: max(60, date.timeIntervalSinceNow))
    }
}

struct CostCard: View {
    @EnvironmentObject var costs: CostScanner

    var body: some View {
        let s = costs.summary
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Estimated cost · 30 days").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if costs.scanning { ProgressView().controlSize(.mini) }
            }
            if s.hasData {
                Text(usd(s.last30)).font(.system(size: 22, weight: .semibold).monospacedDigit())
                Text("Today \(usd(s.today)) · 7 days \(usd(s.last7))")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                DailyBars(values: s.daily).frame(height: 30)
                ForEach(s.models.prefix(3)) { m in
                    HStack {
                        Text(m.id).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(m.usd.map(usd) ?? "no price").monospacedDigit()
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.75))
                }
            } else if !costs.scanning {
                Spacer()
                Text("No Claude Code or Codex sessions in the last 30 days.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
        .help("Estimated at API prices from local transcripts (~/.claude/projects, ~/.codex/sessions). On a subscription this is not what you pay.")
    }

    private func usd(_ value: Double) -> String {
        value.formatted(.currency(code: "USD"))
    }
}

struct DailyBars: View {
    let values: [Double]

    var body: some View {
        GeometryReader { g in
            let top = max(values.max() ?? 0, 0.0001)
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(values.indices, id: \.self) { i in
                    Capsule()
                        .fill(Color.white.opacity(i == values.count - 1 ? 0.9 : 0.35))
                        .frame(height: max(2, g.size.height * values[i] / top))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .accessibilityLabel("Daily spend over the last 30 days")
    }
}

#if DEBUG
extension UsageManager {
    func demo(claude: ProviderUsage, codex: ProviderUsage) {
        self.claude = claude
        self.codex = codex
        lastAttempt = [.claude: Date(), .codex: Date()]
    }
}

extension CostScanner {
    func demo(_ s: CostSummary) {
        summary = s
        lastScan = Date()
    }
}
#endif
