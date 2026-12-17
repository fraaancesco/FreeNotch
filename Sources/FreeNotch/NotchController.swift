import AppKit
import Combine
import SwiftUI

enum NotchTab: String, CaseIterable, Identifiable {
    case home, shelf, agents, tools
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .shelf: return "Shelf"
        case .agents: return "Agents"
        case .tools: return "Tools"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .shelf: return "tray.full.fill"
        case .agents: return "sparkles"
        case .tools: return "square.grid.2x2.fill"
        }
    }
}

enum LiveKind { case music, timer }

@MainActor
final class NotchViewModel: ObservableObject {
    @Published var isOpen = false
    @Published var live: LiveKind?
    @Published var notchSize = CGSize(width: 185, height: 32)
    @Published var hasPhysicalNotch = true
    @Published var tab: NotchTab = NotchTab(rawValue: UserDefaults.standard.string(forKey: "tab") ?? "") ?? .home {
        didSet { UserDefaults.standard.set(tab.rawValue, forKey: "tab") }
    }

    let openSize = CGSize(width: 680, height: 260)

    var closedSize: CGSize {
        live != nil ? CGSize(width: notchSize.width + 110, height: notchSize.height) : notchSize
    }
    var currentSize: CGSize { isOpen ? openSize : closedSize }
    var topRadius: CGFloat { isOpen ? 14 : 6 }
    var bottomRadius: CGFloat { isOpen ? 28 : 12 }
}

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class NotchController {
    let vm = NotchViewModel()
    let nowPlaying = NowPlaying()
    let shelf = ShelfStore()
    let usage = UsageManager()
    let costs = CostScanner()
    let timers = TimerStore()
    let todos = TodoStore()
    let clipboard = ClipboardStore()
    let system = SystemMonitor()

    private let panel: NotchPanel
    private var dragTimer: Timer?
    private var monitors: [Any] = []
    private var closeWork: DispatchWorkItem?
    private var screenFrame: NSRect = .zero
    private var clickMonitor: Any?
    private var bag = Set<AnyCancellable>()

    init() {
        panel = NotchPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let root = NotchRootView()
            .environmentObject(vm)
            .environmentObject(nowPlaying)
            .environmentObject(shelf)
            .environmentObject(usage)
            .environmentObject(costs)
            .environmentObject(timers)
            .environmentObject(todos)
            .environmentObject(clipboard)
            .environmentObject(system)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host

        Publishers.CombineLatest(nowPlaying.$isPlaying.removeDuplicates(), timers.$isRunning.removeDuplicates())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] playing, timing in
                MainActor.assumeIsolated {
                    let kind: LiveKind? = timing ? .timer : (playing ? .music : nil)
                    guard let self, self.vm.live != kind else { return }
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { self.vm.live = kind }
                }
            }
            .store(in: &bag)
    }

    func show() {
        reposition()
        panel.orderFrontRegardless()
        nowPlaying.start()
        panel.acceptsMouseMovedEvents = true
        // Hover is event-driven: no work at all while the mouse is still.
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.tick() }
            return event
        }) { monitors.append(m) }
        // A click outside the open panel closes it, even while a text field has focus.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.outsideClick()
                self?.watchDrag()
            }
        }
    }

    /// Prefers the built-in display with a notch; falls back to the main screen.
    func reposition() {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let f = screen.frame
        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            vm.notchSize = CGSize(width: f.width - left.width - right.width, height: screen.safeAreaInsets.top)
            vm.hasPhysicalNotch = true
        } else {
            vm.notchSize = CGSize(width: 185, height: max(24, f.maxY - screen.visibleFrame.maxY))
            vm.hasPhysicalNotch = false
        }
        screenFrame = f
        let w = vm.openSize.width + 80
        let h = vm.openSize.height + 40
        panel.setFrame(NSRect(x: f.midX - w / 2, y: f.maxY - h, width: w, height: h), display: false)
    }

    func refreshAgents() {
        usage.refreshAll()
        costs.rescan()
    }

    private var closedRect: NSRect {
        let s = vm.closedSize
        return NSRect(x: screenFrame.midX - s.width / 2 - 10, y: screenFrame.maxY - s.height - 6,
                      width: s.width + 20, height: s.height + 8)
    }

    private var openRect: NSRect {
        let s = vm.openSize
        return NSRect(x: screenFrame.midX - s.width / 2 - 14, y: screenFrame.maxY - s.height - 10,
                      width: s.width + 28, height: s.height + 12)
    }

    private var isEditingText: Bool {
        panel.isKeyWindow && panel.firstResponder is NSTextView
    }

    private func tick() {
        let mouse = NSEvent.mouseLocation
        let inside = (vm.isOpen ? openRect : closedRect).contains(mouse)
        let buttonDown = NSEvent.pressedMouseButtons != 0

        if inside {
            closeWork?.cancel()
            closeWork = nil
            if !vm.isOpen { setOpen(true) }
        } else if vm.isOpen, closeWork == nil, !buttonDown, !isEditingText {
            // Stays open while a drag is in progress or text is being typed.
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.closeWork = nil
                    self?.setOpen(false)
                }
            }
            closeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }

        let ignore = !(vm.isOpen && openRect.contains(mouse))
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
    }

    /// Drag sessions from other apps (files from Finder) don't always emit dragged events,
    /// so a short-lived timer follows the mouse only while a button is held down.
    private func watchDrag() {
        guard dragTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tick()
                if NSEvent.pressedMouseButtons == 0 {
                    self.dragTimer?.invalidate()
                    self.dragTimer = nil
                }
            }
        }
        t.tolerance = 0.02
        RunLoop.main.add(t, forMode: .common)
        dragTimer = t
    }

    private func outsideClick() {
        guard vm.isOpen, !openRect.contains(NSEvent.mouseLocation) else { return }
        closeWork?.cancel()
        closeWork = nil
        setOpen(false)
    }

    private func setOpen(_ open: Bool) {
        guard vm.isOpen != open else { return }
        if open {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            // Opened by dragging something onto the notch: go straight to the shelf.
            if NSEvent.pressedMouseButtons != 0 { vm.tab = .shelf }
            nowPlaying.refresh()
            clipboard.poll()
        }
        let anim: Animation = open ? .spring(response: 0.38, dampingFraction: 0.78)
                                   : .spring(response: 0.32, dampingFraction: 0.92)
        withAnimation(anim) { vm.isOpen = open }
        if !open {
            panel.makeFirstResponder(nil)
            if panel.isKeyWindow { panel.resignKey() }
        }
    }
}
