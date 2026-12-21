import SwiftUI
import XCTest

@testable import VideoGrab

final class HUDLayoutTests: XCTestCase {
    // 在旧版解析进度与确定进度的高度临界点来回切换，检查动画期间也不会装卸滚动容器。
    @MainActor func testLivePanelDuringResolutionAndTransfer() async throws {
        _ = NSApplication.shared
        let state = AppState(forTesting: true)
        let suite = "VideoGrab.HUD.Test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = HUDPreferences(defaults: defaults)
        let hud = HUDPanelController(state: state, prefs: prefs)
        hud.isNotchedScreen = true
        hud.notchTopInset = 33.5
        hud.notchWidth = 185
        hud.isExpanded = true
        let rect = CGRect(x: -7500, y: -7500, width: 480, height: 478)
        let panel = HUDPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.ignoresMouseEvents = true
        let host = NSHostingView(rootView: HUDRootView(state: state, prefs: prefs, controller: hud))
        host.sizingOptions = []
        host.wantsLayer = true
        panel.contentView = host
        panel.setFrame(rect, display: true)
        panel.orderBack(nil)
        defer { panel.close() }

        func hasScrollingContent(_ view: NSView) -> Bool {
            view is NSClipView || view.subviews.contains(where: hasScrollingContent)
        }
        func checkTransfer(_ phase: String) async throws {
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(30))
                host.layoutSubtreeIfNeeded()
                XCTAssertFalse(hasScrollingContent(host), phase)
            }
        }

        state.lastActiveURL = "https://www.bilibili.com/video/BV1xx411c7mD"
        state.replaceURLText(state.lastActiveURL)
        host.layoutSubtreeIfNeeded()
        state.isDownloading = true
        state.statusLine = "正在解析视频…"
        state.progress = -1
        hud.restingSize = CGSize(width: 309, height: 33.5)
        try await Task.sleep(for: .milliseconds(350))
        let transferHeight = hud.cardBounds.height
        XCTAssertGreaterThan(transferHeight, 100)
        for fraction in [-1.0, 0.53, -1.0, 0.99] {
            state.progress = fraction
            state.statusLine = fraction < 0 ? "正在解析视频…" : "已下载 38 MB · 9.2 MB/s"
            panel.setContentSize(CGSize(width: rect.width, height: 170))
            try await checkTransfer("进度切换")
            XCTAssertEqual(hud.cardBounds.height, transferHeight, accuracy: 0.5)
            panel.setContentSize(rect.size)
            hud.isExpanded = false
            try await checkTransfer("收起")
            hud.isExpanded = true
            try await checkTransfer("展开")
        }
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(hud.cardBounds.height, transferHeight, accuracy: 0.5)
    }

    // 保持同一个窗口，从空闲切换到完成，复现上一帧高度把底栏裁掉的情况。
    @MainActor func testNotchPanelFollowsContentAndKeepsFooterReachable() async throws {
        _ = NSApplication.shared
        let state = AppState(forTesting: true)
        let suite = "VideoGrab.HUD.Test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = HUDPreferences(defaults: defaults)
        let hud = HUDPanelController(state: state, prefs: prefs)
        hud.isNotchedScreen = true
        hud.notchTopInset = 33.5
        hud.notchWidth = 185
        hud.isExpanded = true
        hud.isPinned = true
        state.saveDir = URL(fileURLWithPath: "/tmp/Downloads", isDirectory: true)
        state.clipboardWatchEnabled = true
        let screen = HUDGeometry.ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1710, height: 1107),
            visibleFrame: CGRect(x: 0, y: 0, width: 1710, height: 1073),
            safeAreaTop: hud.notchTopInset, notchWidth: hud.notchWidth)
        let canvas = HUDGeometry.canvasFrame(
            mode: .notch, edge: .top, metrics: screen,
            maxSize: CGSize(width: HUDPanelController.expandedWidth, height: HUDPanelController.maxExpandedHeight))
        let window = NSWindow(contentRect: canvas, styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: HUDRootView(state: state, prefs: prefs, controller: hud))
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        host.frame = CGRect(origin: .zero, size: canvas.size)
        window.contentView = host
        defer { window.close() }

        @discardableResult
        func measure(_ name: String) async throws -> CGFloat {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(110))
            host.layoutSubtreeIfNeeded()
            let card = hud.cardBounds
            XCTAssertGreaterThan(card.height, 100, name)
            XCTAssertLessThanOrEqual(card.maxY, host.bounds.height + 1, name)
            XCTAssertEqual(card.width, HUDPanelController.expandedWidth, accuracy: 1, name)
            XCTAssertEqual(card.minY, prefs.mode == .notch && hud.isNotchedScreen ? 0 : 6, accuracy: 1, name)
            let frame = HUDGeometry.screenFrame(for: card, in: canvas)
            let footer = CGPoint(x: canvas.midX, y: canvas.maxY - card.maxY + 12)
            XCTAssertTrue(frame.contains(footer), name)
            if let path = ProcessInfo.processInfo.environment["VG_SNAPSHOTS"] {
                let area = CGRect(x: 0, y: 0, width: host.bounds.width, height: min(host.bounds.height, card.maxY + 21))
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: area))
                host.cacheDisplay(in: area, to: rep)
                let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("hud-\(name).png"))
                print("HUD \(name) \(card)")
            }
            return card.height
        }

        let empty = try await measure("idle")
        let url = "https://www.bilibili.com/video/BV1xx411c7mD"
        state.replaceURLText(url)
        try await measure("ready")
        state.isDownloading = true
        state.lastActiveURL = url
        state.statusLine = "已下载 86.2 MB · 9.3 MB/s"
        state.downloadSpeed = "9.3 MB/s"
        state.queueIndex = 2
        state.queueTotal = 5
        state.progress = 0.64
        try await measure("progress")
        state.progress = -1
        state.statusLine = "正在处理视频…"
        try await measure("processing")
        state.queueTotal = 0
        state.isDownloading = false
        state.clearLinks()
        let file = RecentDownload(
            id: UUID(), name: "穿过城市的长镜头 · 从日落到蓝调时刻【第一人称一镜到底】夜幕下的光影漫步 4K [2160p].mp4",
            url: url, saveDir: state.saveDir, date: Date())
        state.lastFinishedItem = file
        state.recentDownloads = [file]
        let complete = try await measure("complete")
        XCTAssertGreaterThan(complete, empty + 46)
        state.saveDir = URL(fileURLWithPath: "/tmp/" + String(repeating: "工作文件", count: 14))
        XCTAssertEqual(state.lastFinishedItem?.local, file.local)
        state.replaceURLText((1...15).map { "https://example.org/video/\($0)" }.joined(separator: "\n"))
        let batch = try await measure("batch")
        state.lastFinishedItem = nil
        state.queueSummary = QueueSummary(succeeded: 13, failed: 2, failures: [])
        try await measure("partial")
        state.queueSummary = nil
        state.lastActiveURL = "https://example.org/video/1"
        state.lastError = "connection timed out"
        try await measure("error")
        state.lastError = ""
        state.clearLinks()
        state.saveDir = file.saveDir
        let restored = try await measure("restored")
        XCTAssertEqual(restored, empty, accuracy: 1)
        XCTAssertGreaterThan(batch, restored + 55)
        hud.notchWidth = 246
        let wide = try await measure("wide-notch")
        XCTAssertGreaterThan(wide, empty + 20)
        hud.isNotchedScreen = false
        try await measure("standalone")
        window.setContentSize(CGSize(width: canvas.width, height: 260))
        state.replaceURLText((1...15).map { "https://example.org/video/\($0)" }.joined(separator: "\n"))
        state.lastError = "connection timed out"
        try await measure("short-screen")
    }
}
