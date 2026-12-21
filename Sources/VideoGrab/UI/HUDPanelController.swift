import AppKit
import Combine
import SwiftUI

final class HUDPanel: NSPanel {
    var allowKey = false

    override var canBecomeKey: Bool { allowKey }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class HUDPanelController: ObservableObject {
    static let shared = HUDPanelController()

    static let expandedWidth: CGFloat = 432
    static let maxExpandedHeight: CGFloat = 420

    @Published var isExpanded = false
    @Published var isPinned = false
    @Published var isHiddenByFullscreen = false
    @Published var isNotchedScreen = false
    @Published var notchWidth: CGFloat = 0
    @Published var notchTopInset: CGFloat = 0
    @Published var restingSize: CGSize = CGSize(width: 185, height: 34)
    private(set) var cardBounds: CGRect = .zero

    func updateCardBounds(_ rect: CGRect) {
        cardBounds = rect
    }

    private let state: AppState
    private let prefs: HUDPreferences

    private var panel: HUDPanel?
    private var cancellables: Set<AnyCancellable> = []
    private var hoverTimer: Timer?
    private var fullscreenTimer: Timer?
    private var hoverExpandTask: Task<Void, Never>?
    private var hoverCollapseTask: Task<Void, Never>?
    private var lastCanvasFrame: CGRect = .zero
    private var currentRestingFrame: CGRect = .zero
    private var currentExpandedFrame: CGRect = .zero
    private var awaitingPointer = false
    private var ignoreCollapseUntil: Date = .distantPast

    private convenience init() { self.init(state:.shared,prefs:.shared) }
    init(state: AppState, prefs: HUDPreferences) {
        self.state = state
        self.prefs = prefs
    }

    func start() {
        guard panel == nil else { return }

        let root = HUDRootView(state: state, prefs: prefs, controller: self)
        let hosting = NSHostingView(rootView: root)
        // 画布由 setFrame 管理，不让内容尺寸变化反向更新 NSPanel 的约束。
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor

        let p = HUDPanel(
            contentRect: CGRect(origin: .zero, size: CGSize(width: Self.expandedWidth + 48, height: Self.maxExpandedHeight + 64)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.contentView = hosting
        self.panel = p

        bindState()
        startTimers()
        refreshCanvasAndMetrics()
    }

    func expand(activateForTyping: Bool = true) {
        hoverExpandTask?.cancel()
        hoverExpandTask = nil
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil

        isHiddenByFullscreen = false
        awaitingPointer = activateForTyping
        ignoreCollapseUntil = Date().addingTimeInterval(0.32)

        if !isExpanded {
            isExpanded = true
        }
        state.refreshFromClipboard()
        panel?.allowKey = true
        panel?.ignoresMouseEvents = false
        refreshCanvasAndMetrics()

        if activateForTyping {
            NSApp.activate(ignoringOtherApps: true)
            panel?.makeKeyAndOrderFront(nil)
        } else {
            panel?.orderFrontRegardless()
        }
    }

    func collapse() {
        hoverExpandTask?.cancel()
        hoverExpandTask = nil
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil

        guard isExpanded else { return }
        isExpanded = false
        panel?.allowKey = false
        recomputeHitFrames()
    }

    func toggleExpanded() {
        if isExpanded {
            collapse()
        } else {
            expand(activateForTyping: true)
        }
    }

    func togglePinned() {
        isPinned.toggle()
        if isPinned {
            hoverCollapseTask?.cancel()
            hoverCollapseTask = nil
        }
    }

    // MARK: - 内部监听与固定画布布局

    private func bindState() {
        prefs.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.refreshCanvasAndMetrics()
                }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(state.$isDownloading, state.$clipboardToast)
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
            Task { @MainActor in
                self?.recomputeHitFrames()
            }
        }
        .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.refreshCanvasAndMetrics()
                }
            }
            .store(in: &cancellables)
    }

    private func startTimers() {
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollHover() }
        }
        fullscreenTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkFullscreen() }
        }
    }

    private func targetScreen() -> NSScreen? {
        if let main = NSScreen.main { return main }
        return NSScreen.screens.first
    }

    private func checkFullscreen() {
        guard prefs.hideInFullscreen, !isExpanded else {
            if isHiddenByFullscreen {
                isHiddenByFullscreen = false
                refreshCanvasAndMetrics()
            }
            return
        }
        guard let screen = targetScreen() else { return }
        let full = HUDGeometry.isAnyOtherAppFullscreen(on: screen)
        if full != isHiddenByFullscreen {
            isHiddenByFullscreen = full
            refreshCanvasAndMetrics()
        }
    }

    private func currentActiveHitRect() -> CGRect {
        if isExpanded {
            // SwiftUI 从左上角计量，AppKit 从屏幕左下角命中。首帧未排版时沿用预估范围。
            let expanded: CGRect
            if let panel, !cardBounds.isEmpty {
                expanded = HUDGeometry.screenFrame(for: cardBounds, in: panel.frame)
            } else {
                expanded = currentExpandedFrame
            }
            return HUDGeometry.hoverContainmentRect(panelFrame: expanded, restingFrame: currentRestingFrame)
        } else {
            return currentRestingFrame.insetBy(dx: -6, dy: -6)
        }
    }

    private func pollHover() {
        guard let panel, panel.isVisible, !isHiddenByFullscreen else {
            hoverExpandTask?.cancel()
            hoverExpandTask = nil
            hoverCollapseTask?.cancel()
            hoverCollapseTask = nil
            return
        }

        let mouse = NSEvent.mouseLocation
        let hitArea = currentActiveHitRect()
        let inside = hitArea.contains(mouse)

        // 透明画布阴影留白区直接穿透鼠标点击到下层应用
        let wantIgnore = !inside
        if panel.ignoresMouseEvents != wantIgnore {
            panel.ignoresMouseEvents = wantIgnore
        }

        if !isExpanded {
            if inside {
                if hoverExpandTask == nil {
                    let delay = prefs.hoverDelay
                    hoverExpandTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        guard let self, !Task.isCancelled else { return }
                        self.hoverExpandTask = nil
                        guard let p = self.panel, p.isVisible,
                              self.currentActiveHitRect().contains(NSEvent.mouseLocation),
                              !self.isExpanded else { return }
                        self.expand(activateForTyping: false)
                    }
                }
            } else {
                hoverExpandTask?.cancel()
                hoverExpandTask = nil
            }
        } else {
            // A keyboard or toolbar expansion starts with the cursor outside the panel.
            // Give it focus until the user enters it or switches windows.
            if inside || !panel.isKeyWindow { awaitingPointer = false }
            if inside || awaitingPointer || (panel.isKeyWindow && panel.firstResponder is NSTextView) {
                hoverCollapseTask?.cancel()
                hoverCollapseTask = nil
            } else if Date() >= ignoreCollapseUntil && !isPinned && NSApp.modalWindow == nil {
                if hoverCollapseTask == nil {
                    hoverCollapseTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 320_000_000)
                        guard let self, !Task.isCancelled else { return }
                        self.hoverCollapseTask = nil
                        guard let p = self.panel, p.isVisible,
                              !self.currentActiveHitRect().contains(NSEvent.mouseLocation),
                              !self.isPinned, NSApp.modalWindow == nil else { return }
                        self.collapse()
                    }
                }
            }
        }
    }

    private func recomputeHitFrames() {
        guard let screen = targetScreen() else { return }
        let metrics = HUDGeometry.metrics(for: screen)
        let isActive = state.isDownloading
        let hasToast = state.clipboardToast != nil

        let resting = HUDGeometry.restingFrame(
            mode: prefs.mode,
            edge: prefs.edge,
            metrics: metrics,
            isActive: isActive,
            hasToast: hasToast
        )
        currentRestingFrame = resting
        if resting.size != .zero && restingSize != resting.size {
            restingSize = resting.size
        }

        currentExpandedFrame = HUDGeometry.expandedFrame(
            mode: prefs.mode,
            edge: prefs.edge,
            metrics: metrics,
            panelSize: CGSize(width: Self.expandedWidth, height: Self.maxExpandedHeight)
        )
    }

    func refreshCanvasAndMetrics() {
        guard let panel, let screen = targetScreen() else { return }

        if isHiddenByFullscreen && !isExpanded {
            if panel.isVisible {
                panel.orderOut(nil)
            }
            return
        }

        let metrics = HUDGeometry.metrics(for: screen)
        let hasNotch = HUDGeometry.hasNotch(metrics)
        if isNotchedScreen != hasNotch { isNotchedScreen = hasNotch }
        if notchWidth != metrics.notchWidth { notchWidth = metrics.notchWidth }
        if notchTopInset != metrics.safeAreaTop { notchTopInset = metrics.safeAreaTop }

        recomputeHitFrames()

        let canvas = HUDGeometry.canvasFrame(
            mode: prefs.mode,
            edge: prefs.edge,
            metrics: metrics,
            maxSize: CGSize(width: Self.expandedWidth, height: Self.maxExpandedHeight)
        )
        guard canvas != .zero else {
            panel.orderOut(nil)
            return
        }

        if canvas != lastCanvasFrame {
            lastCanvasFrame = canvas
            panel.setFrame(canvas, display: true)
        }
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        let inside = currentActiveHitRect().contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents != !inside {
            panel.ignoresMouseEvents = !inside
        }
    }
}
