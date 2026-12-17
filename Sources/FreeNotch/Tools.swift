import AppKit
import SwiftUI

// MARK: - Timer

@MainActor
final class TimerStore: ObservableObject {
    enum Mode: String { case countdown, stopwatch }

    @Published var mode: Mode = .countdown { didSet { if oldValue != mode { reset() } } }
    @Published private(set) var isRunning = false
    @Published private(set) var duration: TimeInterval = 300
    /// Remaining time (countdown) or elapsed time (stopwatch) while paused.
    @Published private(set) var stored: TimeInterval = 300
    private var anchor: Date?
    private var ticker: Timer?

    func value(at now: Date) -> TimeInterval {
        let delta = anchor.map { now.timeIntervalSince($0) } ?? 0
        return mode == .countdown ? max(0, stored - delta) : stored + delta
    }

    func display(at now: Date) -> String {
        let v = value(at: now)
        let t = Int(mode == .countdown ? v.rounded(.up) : v)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                         : String(format: "%d:%02d", t / 60, t % 60)
    }

    func toggle() { isRunning ? pause() : start() }

    func start() {
        guard !isRunning else { return }
        if mode == .countdown, stored <= 0 { stored = duration }
        anchor = Date()
        isRunning = true
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    func pause() {
        stored = value(at: Date())
        stop()
    }

    func reset() {
        stop()
        stored = mode == .countdown ? duration : 0
    }

    func start(minutes: Int) {
        mode = .countdown
        duration = TimeInterval(minutes * 60)
        reset()
        start()
    }

    private func stop() {
        anchor = nil
        isRunning = false
        ticker?.invalidate()
        ticker = nil
    }

    private func check() {
        guard mode == .countdown, isRunning, value(at: Date()) <= 0 else { return }
        reset()
        NSSound(named: "Glass")?.play()
    }
}

// MARK: - To-dos

struct TodoItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var done = false
}

@MainActor
final class TodoStore: ObservableObject {
    @Published private(set) var items: [TodoItem] = []
    private let key = "todos"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([TodoItem].self, from: data) {
            items = saved
        }
    }

    func add(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        items.append(TodoItem(text: trimmed))
        save()
    }

    func toggle(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].done.toggle()
        save()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    func clearDone() {
        items.removeAll(where: \.done)
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: key)
    }
}

// MARK: - Shortcuts

@MainActor
final class ShortcutsStore: ObservableObject {
    @Published private(set) var names: [String] = []
    @Published private(set) var loaded = false
    @Published private(set) var running: String?

    func load() {
        Task {
            let output = await Task.detached(priority: .utility) { ShortcutsStore.exec(["list"]) }.value
            names = (output ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }.sorted()
            loaded = true
        }
    }

    func run(_ name: String) {
        guard running == nil else { return }
        running = name
        Task {
            _ = await Task.detached(priority: .userInitiated) { ShortcutsStore.exec(["run", name]) }.value
            running = nil
        }
    }

    nonisolated static func exec(_ args: [String]) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = args
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Views

enum ToolPane: String, CaseIterable, Identifiable {
    case timer, notes, todos, shortcuts
    var id: String { rawValue }

    var title: String {
        switch self {
        case .timer: return "Timer"
        case .notes: return "Note"
        case .todos: return "Da fare"
        case .shortcuts: return "Comandi"
        }
    }

    var symbol: String {
        switch self {
        case .timer: return "timer"
        case .notes: return "note.text"
        case .todos: return "checklist"
        case .shortcuts: return "square.stack.3d.up.fill"
        }
    }
}

struct ToolsView: View {
    @AppStorage("toolPane") private var paneRaw = ToolPane.timer.rawValue

    private var pane: ToolPane { ToolPane(rawValue: paneRaw) ?? .timer }

    var body: some View {
        HStack(spacing: 10) {
            VStack(spacing: 4) {
                ForEach(ToolPane.allCases) { p in
                    let selected = p == pane
                    Button { paneRaw = p.rawValue } label: {
                        VStack(spacing: 3) {
                            Image(systemName: p.symbol).font(.system(size: 13, weight: .medium))
                            Text(p.title).font(.system(size: 9))
                        }
                        .frame(width: 60, height: 42)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(selected ? 0.16 : 0.04)))
                        .foregroundStyle(Color.white.opacity(selected ? 1 : 0.6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(p.title)
                }
                Spacer(minLength: 0)
            }
            Group {
                switch pane {
                case .timer: TimerToolView()
                case .notes: NotesToolView()
                case .todos: TodosToolView()
                case .shortcuts: ShortcutsToolView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct TimerToolView: View {
    @EnvironmentObject var timers: TimerStore
    private let presets = [1, 3, 5, 10, 15, 25, 45, 60]

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Modalità", selection: $timers.mode) {
                    Text("Timer").tag(TimerStore.Mode.countdown)
                    Text("Cronometro").tag(TimerStore.Mode.stopwatch)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 190)
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    Text(timers.display(at: context.date))
                        .font(.system(size: 44, weight: .light).monospacedDigit())
                }
                HStack(spacing: 8) {
                    Button(timers.isRunning ? "Pausa" : "Avvia") { timers.toggle() }
                        .buttonStyle(NotchButtonStyle(prominent: true))
                    Button("Azzera") { timers.reset() }
                        .buttonStyle(NotchButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if timers.mode == .countdown {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(62), spacing: 6), count: 2), spacing: 6) {
                    ForEach(presets, id: \.self) { m in
                        Button("\(m) min") { timers.start(minutes: m) }
                            .buttonStyle(NotchButtonStyle())
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .card()
    }
}

struct NotesToolView: View {
    @AppStorage("notes") private var text = ""

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(6)
            if text.isEmpty {
                Text("Scrivi una nota…")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.35))
                    .padding(.leading, 11).padding(.top, 6)
                    .allowsHitTesting(false)
            }
        }
        .card()
    }
}

struct TodosToolView: View {
    @EnvironmentObject var todos: TodoStore
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                TextField("Nuova attività", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onSubmit { todos.add(draft); draft = "" }
                if todos.items.contains(where: \.done) {
                    Button("Togli completate") { todos.clearDone() }
                        .buttonStyle(NotchButtonStyle())
                }
            }
            .padding(.horizontal, 10).frame(height: 30)
            .card()

            if todos.items.isEmpty {
                Text("Nessuna attività. Scrivila sopra e premi Invio.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(todos.items) { item in row(item) }
                    }
                }
            }
        }
    }

    private func row(_ item: TodoItem) -> some View {
        HStack(spacing: 8) {
            Button { todos.toggle(item.id) } label: {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(item.done ? 0.5 : 0.85))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.done ? "Segna da fare" : "Segna completata")
            Text(item.text)
                .font(.system(size: 12))
                .strikethrough(item.done)
                .foregroundStyle(Color.white.opacity(item.done ? 0.45 : 0.9))
                .lineLimit(1)
            Spacer()
            Button { todos.remove(item.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.white.opacity(0.35))
            .accessibilityLabel("Elimina attività")
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
    }
}

struct ShortcutsToolView: View {
    @EnvironmentObject var shortcuts: ShortcutsStore

    var body: some View {
        Group {
            if !shortcuts.loaded {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if shortcuts.names.isEmpty {
                VStack(spacing: 8) {
                    Text("Nessun comando rapido.").font(.system(size: 12))
                    Button("Apri Comandi rapidi") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app"))
                    }
                    .buttonStyle(NotchButtonStyle())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 6)], spacing: 6) {
                        ForEach(shortcuts.names, id: \.self) { name in
                            Button { shortcuts.run(name) } label: {
                                HStack(spacing: 6) {
                                    if shortcuts.running == name {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "play.fill").font(.system(size: 9))
                                    }
                                    Text(name).font(.system(size: 11)).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10).frame(height: 30)
                                .card()
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(shortcuts.running != nil)
                        }
                    }
                }
            }
        }
        .onAppear { if !shortcuts.loaded { shortcuts.load() } }
    }
}
