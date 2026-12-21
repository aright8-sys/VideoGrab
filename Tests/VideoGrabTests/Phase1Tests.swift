import XCTest
@testable import VideoGrab

final class Phase1Tests: XCTestCase {

    // MARK: - 下载速度解析

    func testParseSpeedFromYtDlpAndDirectLines() {
        XCTAssertEqual(
            Downloader.parseSpeed("[download]  23.4% of  100.00MiB at   12.40MiB/s ETA 00:06"),
            "12.40MiB/s"
        )
        XCTAssertEqual(
            Downloader.parseSpeed("[download]  5.0% of 10MiB at 850.5KiB/s ETA 00:11"),
            "850.5KiB/s"
        )
        XCTAssertEqual(
            Downloader.parseSpeed("下载中 42%（15.2 MB · 5.2 MB/s）"),
            "5.2 MB/s"
        )
        XCTAssertNil(Downloader.parseSpeed("[info] Downloading video thumbnail"))
        XCTAssertNil(Downloader.parseSpeed(""))
    }

    // MARK: - HUD 几何计算与刘海识别

    func testHasNotchAndRestingFrames() {
        let notched = HUDGeometry.ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1710, height: 1107),
            visibleFrame: CGRect(x: 0, y: 0, width: 1710, height: 1073),
            safeAreaTop: 33.5,
            notchWidth: 185
        )
        XCTAssertTrue(HUDGeometry.hasNotch(notched))

        let notchIdle = HUDGeometry.restingFrame(
            mode: .notch, edge: .top, metrics: notched, isActive: false, hasToast: false
        )
        XCTAssertEqual(notchIdle.width, 185, accuracy: 0.01, "静默刘海宽度必须严格等于物理刘海宽度")
        XCTAssertEqual(notchIdle.height, 33.5, accuracy: 0.01, "静默刘海高度必须严格等于安全区顶部高度")
        XCTAssertEqual(notchIdle.maxY, notched.frame.maxY, accuracy: 0.01, "刘海模式应紧贴屏幕最顶部")
        XCTAssertEqual(notchIdle.midX, notched.frame.midX, accuracy: 0.01)

        let notchBusy = HUDGeometry.restingFrame(
            mode: .notch, edge: .top, metrics: notched, isActive: true, hasToast: false
        )
        XCTAssertEqual(notchBusy.width, 185 + 124, accuracy: 0.01, "下载/提示态应为左右对称双翼")
        XCTAssertEqual(notchBusy.height, 33.5, accuracy: 0.01)
        XCTAssertEqual(notchBusy.midX, notched.frame.midX, accuracy: 0.01)

        let notchExpanded = HUDGeometry.expandedFrame(
            mode: .notch, edge: .top, metrics: notched, panelSize: CGSize(width: 560, height: 430)
        )
        XCTAssertEqual(notchExpanded.maxY, notched.frame.maxY, accuracy: 0.01, "展开面板上缘必须贴合屏幕顶部无缝隙")
        XCTAssertTrue(notchExpanded.contains(notchIdle), "展开面板必须完整包含静默刘海区域，防止悬停闪烁")

        let plain = HUDGeometry.ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
            safeAreaTop: 0,
            notchWidth: 0
        )
        XCTAssertFalse(HUDGeometry.hasNotch(plain))

        let leftEdge = HUDGeometry.restingFrame(
            mode: .edge, edge: .left, metrics: plain, isActive: false, hasToast: false
        )
        XCTAssertEqual(leftEdge.minX, plain.visibleFrame.minX + 6, accuracy: 0.01)

        let rightEdge = HUDGeometry.restingFrame(
            mode: .edge, edge: .right, metrics: plain, isActive: false, hasToast: false
        )
        XCTAssertEqual(rightEdge.maxX, plain.visibleFrame.maxX - 6, accuracy: 0.01)

        let simpleTop = HUDGeometry.restingFrame(
            mode: .simple, edge: .top, metrics: plain, isActive: false, hasToast: false
        )
        XCTAssertEqual(simpleTop.height, 26, accuracy: 0.01)

        let top = HUDGeometry.restingFrame(
            mode: .notch, edge: .top, metrics: plain, isActive: false, hasToast: false
        )
        XCTAssertFalse(top.isEmpty)
        XCTAssertTrue(plain.visibleFrame.contains(top))
        XCTAssertEqual(top.midX, plain.frame.midX, accuracy: 0.01)
    }

    func testExpandedFrameClampsWithinSmallScreenVisibleBounds() {
        let small = HUDGeometry.ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 500, height: 420),
            visibleFrame: CGRect(x: 0, y: 40, width: 500, height: 355),
            safeAreaTop: 0,
            notchWidth: 0
        )
        let expanded = HUDGeometry.expandedFrame(
            mode: .edge,
            edge: .right,
            metrics: small,
            panelSize: CGSize(width: 560, height: 430)
        )
        let safe = small.visibleFrame.insetBy(dx: 8, dy: 8)
        XCTAssertGreaterThanOrEqual(expanded.minX, safe.minX - 0.01)
        XCTAssertLessThanOrEqual(expanded.maxX, safe.maxX + 0.01)
        XCTAssertGreaterThanOrEqual(expanded.minY, safe.minY - 0.01)
        XCTAssertLessThanOrEqual(expanded.maxY, safe.maxY + 0.01)
    }

    func testCanvasFrameContainsRestingAndExpandedFrames() {
        let notched = HUDGeometry.ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1710, height: 1107),
            visibleFrame: CGRect(x: 0, y: 0, width: 1710, height: 1073),
            safeAreaTop: 33.5,
            notchWidth: 185
        )
        let maxSize = CGSize(width: 388, height: 420)
        let canvas = HUDGeometry.canvasFrame(mode: .notch, edge: .top, metrics: notched, maxSize: maxSize)
        let resting = HUDGeometry.restingFrame(mode: .notch, edge: .top, metrics: notched, isActive: true, hasToast: false)
        let expanded = HUDGeometry.expandedFrame(mode: .notch, edge: .top, metrics: notched, panelSize: CGSize(width: 388, height: 172))
        XCTAssertTrue(canvas.contains(resting), "固定画布必须完整包含静默双翼区域")
        XCTAssertTrue(canvas.contains(expanded), "固定画布必须完整包含展开面板区域")

        let plain = HUDGeometry.ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
            safeAreaTop: 0,
            notchWidth: 0
        )
        let leftCanvas = HUDGeometry.canvasFrame(mode: .edge, edge: .left, metrics: plain, maxSize: maxSize)
        let leftExpanded = HUDGeometry.expandedFrame(mode: .edge, edge: .left, metrics: plain, panelSize: CGSize(width: 388, height: 260))
        XCTAssertTrue(leftCanvas.contains(leftExpanded))
    }

    // MARK: - HUD 偏好持久化

    @MainActor
    func testMenuBarOnlyPreferenceMigratesToNotchWithHotkeyDisabled() {
        let suite = "VideoGrab.Phase1Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("hidden", forKey: "VideoGrab.hud.mode")
        defaults.set(false, forKey: "VideoGrab.hud.globalHotkeyEnabled")

        let prefs = HUDPreferences(defaults: defaults)
        XCTAssertEqual(prefs.mode, .notch)
        XCTAssertEqual(defaults.string(forKey: "VideoGrab.hud.mode"), "notch")
        XCTAssertFalse(prefs.globalHotkeyEnabled)
        XCTAssertNil(HUDMode(rawValue: "hidden"))
    }

    @MainActor
    func testHUDPreferencesRoundTripAndClamping() {
        let suite = "VideoGrab.Phase1Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = HUDPreferences(defaults: defaults)
        XCTAssertEqual(prefs.mode, .notch)
        XCTAssertEqual(prefs.edge, .top)
        XCTAssertEqual(prefs.hoverDelay, 0.18, accuracy: 0.001)
        XCTAssertTrue(prefs.hideInFullscreen)
        XCTAssertTrue(prefs.globalHotkeyEnabled)

        prefs.mode = .edge
        prefs.edge = .right
        prefs.hoverDelay = 2.5
        prefs.panelOpacity = 0.2
        prefs.hideInFullscreen = false
        prefs.globalHotkeyEnabled = false

        let reloaded = HUDPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.mode, .edge)
        XCTAssertEqual(reloaded.edge, .right)
        XCTAssertEqual(reloaded.hoverDelay, 1.0, accuracy: 0.001)
        XCTAssertEqual(reloaded.panelOpacity, 0.65, accuracy: 0.001)
        XCTAssertFalse(reloaded.hideInFullscreen)
        XCTAssertFalse(reloaded.globalHotkeyEnabled)
    }

    // MARK: - 拖拽入队、Toast 与防休眠生命周期

    @MainActor
    func testIngestDroppedTextDeduplicatesAndSetsToast() {
        let state = AppState(forTesting: true)
        let added1 = state.ingestDroppedText("看下这个 https://www.bilibili.com/video/BV1xx411c7mD。和 https://www.bilibili.com/video/BV1xx411c7mD")
        XCTAssertEqual(added1, 1)
        XCTAssertEqual(state.linkLines.count, 1)
        XCTAssertEqual(state.clipboardToast, "已捕获 bilibili.com")

        let addedRepeat = state.ingestDroppedText("https://www.bilibili.com/video/BV1xx411c7mD")
        XCTAssertEqual(addedRepeat, 0)
        XCTAssertEqual(state.linkLines.count, 1)

        let addedTwo = state.ingestDroppedText("https://vimeo.com/1 https://youtu.be/abc")
        XCTAssertEqual(addedTwo, 2)
        XCTAssertEqual(state.linkLines.count, 3)
        XCTAssertEqual(state.clipboardToast, "已捕获 2 条链接")
    }

    @MainActor
    func testAppNapProtectionLifecycle() {
        let state = AppState(forTesting: true)
        XCTAssertFalse(state.isAppNapPrevented)
        state.beginDownloadActivity()
        XCTAssertTrue(state.isAppNapPrevented)
        state.endDownloadActivity()
        XCTAssertFalse(state.isAppNapPrevented)
    }
}
