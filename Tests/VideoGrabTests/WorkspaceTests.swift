import CryptoKit
import SwiftUI
import XCTest

@testable import VideoGrab

final class WorkspaceTests: XCTestCase {
    private func startMovieServer(in folder: URL) throws -> (Process, String) {
        let server = Process()
        let pipe = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        server.arguments = [
            "python3", "-u", "-c",
            """
            import http.server
            server=http.server.ThreadingHTTPServer(('127.0.0.1',0),http.server.SimpleHTTPRequestHandler)
            print(server.server_port,flush=True)
            server.serve_forever()
            """,
        ]
        server.currentDirectoryURL = folder
        server.standardOutput = pipe
        server.standardError = FileHandle.nullDevice
        try server.run()
        let port = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(
            in: .whitespacesAndNewlines)
        XCTAssertNotNil(Int(port))
        return (server, "http://127.0.0.1:\(port)/test.mp4")
    }

    @MainActor func testHUDCompletionFollowsDownloadedFile() async throws {
        guard let movie = ProcessInfo.processInfo.environment["VG_TEST_MOVIE"] else {
            throw XCTSkip("Run scripts/test-media.sh to include the local sample")
        }
        let source = URL(fileURLWithPath: movie)
        let root = source.deletingLastPathComponent()
        let (server, url) = try startMovieServer(in: root)
        defer { if server.isRunning { server.terminate() } }
        let target = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: target) }

        let state = AppState(forTesting: true)
        state.saveDir = target
        state.replaceURLText(url)
        state.startDownload()
        XCTAssertTrue(state.canPause)
        for _ in 0..<150 where state.isDownloading {
            try await Task.sleep(for: .milliseconds(100))
        }
        defer { if state.isDownloading { state.cancelDownload() } }
        let item = try XCTUnwrap(state.lastFinishedItem, state.lastError)
        XCTAssertTrue(state.linkLines.isEmpty)
        XCTAssertEqual(item, state.recentDownloads.first)
        state.saveDir = root
        XCTAssertEqual(item.saveDir, target)
        XCTAssertEqual(try Data(contentsOf: item.local), try Data(contentsOf: source))
        state.removeRecord(item)
        XCTAssertNil(state.lastFinishedItem)
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.local.path))
    }

    @MainActor func testCancelThenRestartEngine() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let binary = env["VG_TEST_ENGINE"], let movie = env["VG_TEST_MOVIE"] else {
            throw XCTSkip("Run scripts/test-media.sh to include the engine")
        }
        let folder = URL(fileURLWithPath: movie).deletingLastPathComponent()
        let engine = EngineClient(executable: URL(fileURLWithPath: binary))
        let (server, url) = try startMovieServer(in: folder)
        defer { if server.isRunning { server.terminate() } }
        let target = folder.appendingPathComponent("completed.mp4")
        let next = EngineRequest(URL: url, Destination: target.path)
        let done = expectation(description: "new job finishes")
        for index in 0..<5 {
            let cancelled = EngineRequest(URL: url, Destination: folder.appendingPathComponent("cancelled-\(index).mp4").path)
            engine.start(
                cancelled, progress: { _, _ in XCTFail("stale progress") }, finish: { _ in XCTFail("stale callback") })
            engine.cancel()
        }
        engine.start(
            next, progress: { _, _ in },
            finish: { result in
                if case .failure(let message) = result { XCTFail(message) }
                done.fulfill()
            })
        await fulfillment(of: [done], timeout: 15)
        XCTAssertEqual(try Data(contentsOf: target), try Data(contentsOf: URL(fileURLWithPath: movie)))
    }
    func testArchiveTamperAndRollback() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let current = dir.appendingPathComponent("VideoGrab.app")
        let backup = dir.appendingPathComponent("backup.app")
        try Data("old".utf8).write(to: current)
        let digest = try SelfUpdater.sha256Hex(of: current)
        let manifest = UpdateChecker.Manifest(version: "3.0.0", asset: "VideoGrab.zip", sha256: digest)
        XCTAssertTrue(manifest.isValid)
        XCTAssertFalse(
            UpdateChecker.isTrustedZipURL(
                URL(
                    string:
                        "https://github.com/aright8-sys/VideoGrab/releases/download/v3.0.0/VideoGrab.zip?x=redirection"
                )!))
        XCTAssertThrowsError(
            try SelfUpdater.replace(
                current: current, newApp: dir.appendingPathComponent("missing.app"), backup: backup))
        XCTAssertEqual(try SelfUpdater.sha256Hex(of: current), digest)
        try Data("altered".utf8).write(to: current)
        XCTAssertNotEqual(try SelfUpdater.sha256Hex(of: current), digest)
    }
    func testHistoryRoundtrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(key: SymmetricKey(size: .bits256), root: root)
        let item = RecentDownload(
            id: UUID(), name: "demo.mp4", url: "https://youtu.be/demo?token=secret", saveDir: root, date: Date())
        try store.insert(item)
        let saved = try store.load()
        XCTAssertEqual(saved, [item])
        XCTAssertEqual(saved.first?.platform, "YouTube")
        XCTAssertNil(
            try Data(contentsOf: root.appendingPathComponent("history.sqlite")).range(of: Data("secret".utf8)))
        try store.remove(item.id)
        XCTAssertTrue(try store.load().isEmpty)
    }
    func testTorrentInputs() {
        let magnet = "magnet:?xt=urn:btih:" + String(repeating: "a", count: 40)
        XCTAssertEqual(TorrentLink.normalize(String(repeating: "a", count: 40)), magnet)
        XCTAssertEqual(
            TorrentLink.normalize("thunder://" + Data(("AA" + magnet + "ZZ").utf8).base64EncodedString()), magnet)
        XCTAssertNil(TorrentLink.normalize("thunder://bad"))
        let tree = TorrentItem.tree([
            EngineFile(Index: 0, Path: "A/1", Size: 1), EngineFile(Index: 1, Path: "A/2", Size: 2),
        ])
        XCTAssertEqual(tree.first?.size, 3)
        XCTAssertEqual(tree.first?.ids, [0, 1])
    }
    func testProxySettings() {
        XCTAssertTrue(ProxyChoice.valid("http://127.0.0.1:7897"))
        XCTAssertFalse(ProxyChoice.valid("http://user:pass@proxy.example:80"))
        XCTAssertFalse(ProxyChoice.valid("http://proxy.example:99999"))
    }
    @MainActor func testWindowLayouts() async throws {
        _ = NSApplication.shared
        let state = AppState(forTesting: true)
        let suite = "VideoGrab.Snapshot." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = HUDPreferences(defaults: defaults)
        let hud = HUDPanelController(state: state, prefs: prefs)
        let router = MainWindowRouter()
        let path = ProcessInfo.processInfo.environment["VG_SNAPSHOTS"]
        func render<V: View>(_ view: V, _ size: CGSize, _ name: String, _ dark: Bool = false) async throws {
            let rect = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: view)
            host.frame = rect
            window.contentView = host
            window.isReleasedWhenClosed = false
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(host.frame.width, size.width + 1)
            if let path {
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
            }
        }
        let root = MainWindowView(state: state, prefs: prefs, hudController: hud, router: router)
        try await render(root, CGSize(width: 908, height: 576), "downloads")
        state.replaceURLText("https://www.bilibili.com/video/BV1xx411c7mD")
        state.recentDownloads = [
            RecentDownload(
                id: UUID(), name: "City of Light  [1080p].mp4", url: "https://youtu.be/demo",
                saveDir: state.saveDir, date: Date())
        ]
        try await render(root, CGSize(width: 754, height: 500), "compact", true)
        state.replaceURLText("https://example.org/" + String(repeating: "segment", count: 90))
        state.isDownloading = true
        state.statusLine = "已下载 38.2 MB · 9.3 MB/s"
        state.progress = 0.64
        try await render(root, CGSize(width: 754, height: 500), "progress")
        state.isDownloading = false
        state.replaceURLText("https://www.bilibili.com/video/BV1xx411c7mD")
        for tab in [MainWindowTab.workspace, .history, .torrent, .settings] {
            router.selectedTab = tab
            try await render(root, CGSize(width: 800, height: 550), tab.rawValue)
        }
    }
}
