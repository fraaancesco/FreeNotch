import AppKit
import SwiftUI

// MARK: - Timer

@MainActor
final class TimerStore: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case pomodoro, countdown, stopwatch
        var id: String { rawValue }
        var title: String {
            switch self {
            case .pomodoro: return "Pomodoro"
            case .countdown: return "Timer"
            case .stopwatch: return "Stopwatch"
            }
        }
    }

    enum Phase: String, CaseIterable, Identifiable {
        case focus, shortBreak, longBreak
        var id: String { rawValue }
        var title: String {
            switch self {
            case .focus: return "Focus"
            case .shortBreak: return "Short break"
            case .longBreak: return "Long break"
            }
        }
        var minutes: Int {
            switch self {
            case .focus: return 25
            case .shortBreak: return 5
            case .longBreak: return 15
            }
        }
        var symbol: String {
            switch self {
            case .focus: return "brain.head.profile"
            case .shortBreak: return "cup.and.saucer.fill"
            case .longBreak: return "leaf.fill"
            }
        }
    }

    static let sessionsPerCycle = 4
    static let focusTint = Color(red: 1, green: 0.4, blue: 0.32)
    static let breakTint = Color(red: 0.36, green: 0.85, blue: 0.52)

    @Published var mode: Mode {
        didSet {
            guard oldValue != mode else { return }
            defaults.set(mode.rawValue, forKey: "timerMode")
            reset()
        }
    }
    @Published var autoContinue: Bool {
        didSet { defaults.set(autoContinue, forKey: "pomodoroAutoContinue") }
    }
    @Published private(set) var isRunning = false
    @Published private(set) var duration: TimeInterval
    /// Remaining time (countdowns) or elapsed time (stopwatch) while paused.
    @Published private(set) var stored: TimeInterval = 0
    @Published private(set) var phase: Phase = .focus
    /// Focus sessions completed in the current cycle of four.
    @Published private(set) var cycleCount = 0
    @Published private(set) var todayCount = 0

    private let defaults = UserDefaults.standard
    private var anchor: Date?
    private var ticker: Timer?

    init() {
        let d = UserDefaults.standard
        mode = Mode(rawValue: d.string(forKey: "timerMode") ?? "") ?? .pomodoro
        autoContinue = d.object(forKey: "pomodoroAutoContinue") as? Bool ?? true
        let saved = d.double(forKey: "countdownDuration")
        duration = saved > 0 ? saved : 300
        if d.string(forKey: "pomodoroDay") == Self.dayKey() { todayCount = d.integer(forKey: "pomodoroCount") }
        stored = countsDown ? total : 0
    }

    var total: TimeInterval {
        switch mode {
        case .pomodoro: return TimeInterval(phase.minutes * 60)
        case .countdown: return duration
        case .stopwatch: return 0
        }
    }

    var countsDown: Bool { mode != .stopwatch }
    var isPristine: Bool { !isRunning && stored == (countsDown ? total : 0) }

    var tint: Color {
        switch mode {
        case .pomodoro: return phase == .focus ? Self.focusTint : Self.breakTint
        case .countdown: return .orange
        case .stopwatch: return Color(red: 0.4, green: 0.75, blue: 1)
        }
    }

    var symbol: String {
        switch mode {
        case .pomodoro: return phase.symbol
        case .countdown: return "timer"
        case .stopwatch: return "stopwatch"
        }
    }

    func value(at now: Date) -> TimeInterval {
        let delta = anchor.map { now.timeIntervalSince($0) } ?? 0
        return countsDown ? max(0, stored - delta) : stored + delta
    }

    /// Ring progress: the remaining share for countdowns, the current minute for the stopwatch.
    func fraction(at now: Date) -> Double {
        let v = value(at: now)
        if !countsDown { return v.truncatingRemainder(dividingBy: 60) / 60 }
        return total > 0 ? v / total : 0
    }

    func display(at now: Date) -> String {
        let v = value(at: now)
        let t = Int(countsDown ? v.rounded(.up) : v)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                         : String(format: "%d:%02d", t / 60, t % 60)
    }

    func toggle() { isRunning ? pause() : start() }

    func start() {
        guard !isRunning else { return }
        if countsDown, stored <= 0 { stored = total }
        anchor = Date()
        isRunning = true
        guard countsDown else { return }
        let t = Timer(fire: Date().addingTimeInterval(stored), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    func pause() {
        stored = value(at: Date())
        stop()
    }

    func reset() {
        stop()
        stored = countsDown ? total : 0
    }

    func start(minutes: Int) {
        mode = .countdown
        duration = TimeInterval(minutes * 60)
        defaults.set(duration, forKey: "countdownDuration")
        reset()
        start()
    }

    func select(_ p: Phase) {
        mode = .pomodoro
        phase = p
        reset()
    }

    func skip() {
        guard mode == .pomodoro else { return }
        advance(completed: false)
    }

    var nextPhase: Phase {
        switch phase {
        case .focus: return cycleCount + 1 >= Self.sessionsPerCycle ? .longBreak : .shortBreak
        case .shortBreak, .longBreak: return .focus
        }
    }

    private func advance(completed: Bool) {
        stop()
        switch phase {
        case .focus:
            if completed {
                cycleCount += 1
                recordToday()
                phase = cycleCount >= Self.sessionsPerCycle ? .longBreak : .shortBreak
            } else {
                phase = .shortBreak
            }
        case .shortBreak:
            phase = .focus
        case .longBreak:
            phase = .focus
            cycleCount = 0
        }
        stored = total
        if completed && autoContinue { start() }
    }

    private func recordToday() {
        let key = Self.dayKey()
        if defaults.string(forKey: "pomodoroDay") != key { todayCount = 0 }
        todayCount += 1
        defaults.set(key, forKey: "pomodoroDay")
        defaults.set(todayCount, forKey: "pomodoroCount")
    }

    private static func dayKey() -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    private func stop() {
        anchor = nil
        isRunning = false
        ticker?.invalidate()
        ticker = nil
    }

    private func check() {
        guard countsDown, isRunning, value(at: Date()) <= 0 else { return }
        if mode == .pomodoro {
            NSSound(named: phase == .focus ? "Glass" : "Hero")?.play()
            advance(completed: true)
        } else {
            reset()
            NSSound(named: "Glass")?.play()
        }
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

// MARK: - Views

enum ToolPane: String, CaseIterable, Identifiable {
    case timer, clipboard, notes, todos
    var id: String { rawValue }

    var title: String {
        switch self {
        case .timer: return "Timer"
        case .clipboard: return "Clipboard"
        case .notes: return "Notes"
        case .todos: return "To-do"
        }
    }

    var symbol: String {
        switch self {
        case .timer: return "timer"
        case .clipboard: return "doc.on.clipboard"
        case .notes: return "note.text"
        case .todos: return "checklist"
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
                case .clipboard: ClipboardToolView()
                case .notes: NotesToolView()
                case .todos: TodosToolView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct TimerToolView: View {
    @EnvironmentObject var timers: TimerStore

    var body: some View {
        HStack(spacing: 18) {
            TimerRing()
                .frame(width: 148, height: 148)
            VStack(alignment: .leading, spacing: 10) {
                Picker("Mode", selection: $timers.mode) {
                    ForEach(TimerStore.Mode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                switch timers.mode {
                case .pomodoro: PomodoroOptions()
                case .countdown: CountdownPresets()
                case .stopwatch:
                    Text("Counts up until you pause it. The ring shows the current minute.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                TimerControls()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .card()
    }
}

struct TimerRing: View {
    @EnvironmentObject var timers: TimerStore

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.25, paused: !timers.isRunning)) { ctx in
            let f = timers.fraction(at: ctx.date)
            ZStack {
                Circle().stroke(Color.white.opacity(0.08), lineWidth: 8)
                Circle()
                    .trim(from: 0, to: max(0.001, f))
                    .stroke(timers.tint, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.25), value: f)
                VStack(spacing: 3) {
                    Image(systemName: timers.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(timers.tint)
                    Text(timers.display(at: ctx.date))
                        .font(.system(size: 32, weight: .light).monospacedDigit())
                    Text(caption)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(4)
        }
        .accessibilityElement(children: .combine)
    }

    private var caption: String {
        let base = timers.mode == .pomodoro ? timers.phase.title : timers.mode.title
        return !timers.isRunning && !timers.isPristine ? "\(base) · paused" : base
    }
}

struct PomodoroOptions: View {
    @EnvironmentObject var timers: TimerStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(TimerStore.Phase.allCases) { p in
                    Button { timers.select(p) } label: {
                        HStack(spacing: 4) {
                            Text(p.title)
                            Text("\(p.minutes)m").opacity(0.6).monospacedDigit()
                        }
                    }
                    .buttonStyle(NotchButtonStyle(prominent: timers.phase == p))
                }
            }
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    ForEach(0..<TimerStore.sessionsPerCycle, id: \.self) { i in
                        Circle()
                            .fill(i < timers.cycleCount ? TimerStore.focusTint : Color.white.opacity(0.15))
                            .frame(width: 8, height: 8)
                    }
                }
                .help("Focus sessions in this cycle. A long break comes after \(TimerStore.sessionsPerCycle).")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(timers.cycleCount) of \(TimerStore.sessionsPerCycle) focus sessions")
                Text("\(timers.todayCount) today")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Toggle("Auto-start next", isOn: $timers.autoContinue)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct CountdownPresets: View {
    @EnvironmentObject var timers: TimerStore
    private let presets = [1, 3, 5, 10, 15, 30, 45, 60]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
            ForEach(presets, id: \.self) { m in
                Button("\(m) min") { timers.start(minutes: m) }
                    .buttonStyle(NotchButtonStyle(prominent: Int(timers.duration) == m * 60))
            }
        }
    }
}

struct TimerControls: View {
    @EnvironmentObject var timers: TimerStore

    var body: some View {
        HStack(spacing: 12) {
            Button { timers.toggle() } label: {
                Image(systemName: timers.isRunning ? "pause.fill" : "play.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(timers.tint))
                    .foregroundStyle(Color.black)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(timers.isRunning ? "Pause" : "Start")
            .accessibilityLabel(timers.isRunning ? "Pause" : "Start")

            roundButton("arrow.counterclockwise", label: "Reset") { timers.reset() }
                .disabled(timers.isPristine)
                .opacity(timers.isPristine ? 0.4 : 1)
            if timers.mode == .pomodoro {
                roundButton("forward.end.fill", label: "Skip to \(timers.nextPhase.title.lowercased())") { timers.skip() }
            }
        }
    }

    private func roundButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.white.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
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
                Text("Write a note…")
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
                TextField("New task", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onSubmit { todos.add(draft); draft = "" }
                if todos.items.contains(where: \.done) {
                    Button("Clear completed") { todos.clearDone() }
                        .buttonStyle(NotchButtonStyle())
                }
            }
            .padding(.horizontal, 10).frame(height: 30)
            .card()

            if todos.items.isEmpty {
                Text("No tasks. Type one above and press Return.")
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
            .accessibilityLabel(item.done ? "Mark as to-do" : "Mark as done")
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
            .accessibilityLabel("Delete task")
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
    }
}

#if DEBUG
extension TimerStore {
    func demoPomodoro() {
        mode = .pomodoro
        phase = .focus
        cycleCount = 2
        todayCount = 5
        stored = 18 * 60 + 42
        start()
    }
}
#endif
