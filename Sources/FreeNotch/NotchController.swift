import AppKit
import Combine
import SwiftUI

@MainActor
final class NotchViewModel: ObservableObject {
    @Published var isOpen = false
    @Published var live = false
    @Published var notchSize = CGSize(width: 185, height: 32)
    @Published var hasPhysicalNotch = true

    let openSize = CGSize(width: 640, height: 200)

    var closedSize: CGSize {
        live ? CGSize(width: notchSize.width + 84, height: notchSize.height) : notchSize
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

    private let panel: NotchPanel
    private var timer: Timer?
    private var closeWork: DispatchWorkItem?
    private var screenFrame: NSRect = .zero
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
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host

        nowPlaying.$isPlaying
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] playing in
                MainActor.assumeIsolated {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { self?.vm.live = playing }
                }
            }
            .store(in: &bag)
    }

    func show() {
        reposition()
        panel.orderFrontRegardless()
        nowPlaying.start()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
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
        panel.setFrame(NSRect(x: f.midX - w / 2, y: f.maxY - h, width: w, height: h), display: true)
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

    private func tick() {
        let mouse = NSEvent.mouseLocation
        let inside = (vm.isOpen ? openRect : closedRect).contains(mouse)
        let buttonDown = NSEvent.pressedMouseButtons != 0

        if inside {
            closeWork?.cancel()
            closeWork = nil
            if !vm.isOpen { setOpen(true) }
        } else if vm.isOpen, closeWork == nil, !buttonDown {
            // Keeps the panel open while a drag from the shelf is still in progress.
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

    private func setOpen(_ open: Bool) {
        guard vm.isOpen != open else { return }
        if open {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            nowPlaying.refresh()
        }
        let anim: Animation = open ? .spring(response: 0.38, dampingFraction: 0.78)
                                   : .spring(response: 0.32, dampingFraction: 0.92)
        withAnimation(anim) { vm.isOpen = open }
        if !open, panel.isKeyWindow { panel.resignKey() }
    }
}
