import XCTest
@testable import VideoGrab

final class Phase0Tests: XCTestCase {

    // MARK: - ResolverRegistry

    func testResolverRegistryMatchesKnownSitesAndRejectsSpoofedDomains() async throws {
        let registry = ResolverRegistry.shared

        XCTAssertEqual(registry.resolver(for: URL(string: "https://weixin.qq.com/sph/AgJUW8v3HU")!)?.displayName, "视频号")
        XCTAssertEqual(registry.resolver(for: URL(string: "https://www.xinpianchang.com/a123456")!)?.displayName, "新片场")
        XCTAssertEqual(registry.resolver(for: URL(string: "https://vimeo.com/123456")!)?.displayName, "Vimeo")
        XCTAssertEqual(registry.resolver(for: URL(string: "https://www.pinterest.com/pin/123456/")!)?.displayName, "Pinterest")

        // 假后缀或前缀伪装域名不得命中专用解析器
        XCTAssertNil(registry.resolver(for: URL(string: "https://xinpianchang.com.evil.com/a123456")!))
        XCTAssertNil(registry.resolver(for: URL(string: "https://vimeo.com.evil.com/123456")!))
        XCTAssertNil(registry.resolver(for: URL(string: "https://evil-pinterest.com/pin/123456/")!))

        // 未知站点返回 nil，交由 yt-dlp 与嗅探器处理
        let unknown = URL(string: "https://example.com/watch/1")!
        XCTAssertNil(registry.resolver(for: unknown))
        let resolved = try await registry.resolve(unknown, context: ResolveContext(quality: .best, proxyURL: nil))
        XCTAssertNil(resolved)
    }

    func testVimeoSiteResolverReturnsUnsupported() async throws {
        let result = try await ResolverRegistry.shared.resolve(
            URL(string: "https://vimeo.com/987654")!,
            context: ResolveContext(quality: .best, proxyURL: nil)
        )
        if case .unsupported(let reason) = result {
            XCTAssertTrue(reason.contains("DRM"))
        } else {
            XCTFail("Vimeo 应返回 unsupported")
        }
    }

    // MARK: - Sniffer 纯解析与分类

    func testClassifyMediaAndRejectSegmentsOrStaticAssets() {
        XCTAssertEqual(Sniffer.classifyMedia(url: "https://cdn.example.com/live/index.m3u8?token=1"), .hls)
        XCTAssertEqual(Sniffer.classifyMedia(url: "https://cdn.example.com/stream/manifest.mpd"), .dash)
        XCTAssertEqual(Sniffer.classifyMedia(url: "https://cdn.example.com/video/clip.mp4?expires=999"), .direct)
        XCTAssertEqual(Sniffer.classifyMedia(url: "https://cdn.example.com/stream?id=42", mimeType: "application/vnd.apple.mpegurl"), .hls)
        XCTAssertEqual(Sniffer.classifyMedia(url: "https://cdn.example.com/stream?id=42", mimeType: "application/dash+xml"), .dash)
        XCTAssertEqual(Sniffer.classifyMedia(url: "https://cdn.example.com/file?id=42", mimeType: "video/mp4"), .direct)

        // 分片与静态资源必须过滤
        XCTAssertNil(Sniffer.classifyMedia(url: "https://cdn.example.com/seg-001.ts"))
        XCTAssertNil(Sniffer.classifyMedia(url: "https://cdn.example.com/chunk-001.m4s"))
        XCTAssertNil(Sniffer.classifyMedia(url: "https://cdn.example.com/stream", mimeType: "video/mp2t"))
        XCTAssertNil(Sniffer.classifyMedia(url: "https://cdn.example.com/cover.jpg"))
        XCTAssertNil(Sniffer.classifyMedia(url: "https://cdn.example.com/app.js"))
        XCTAssertNil(Sniffer.classifyMedia(url: "https://cdn.example.com/sub.vtt"))
    }

    func testExtractFromHTMLHandlesRelativeProtocolEscapedJSONAndFiltersNoise() {
        let pageURL = URL(string: "https://video.example.com/watch/100")!
        let html = #"""
        <!doctype html>
        <html>
        <head>
            <meta property="og:title" content="测试视频 &amp; 片段">
            <title>Fallback Title</title>
        </head>
        <body>
            <img src="https://cdn.example.com/poster.png">
            <script>
                window.__PLAYER__ = {
                    "seg": "https://cdn.example.com/part01.ts",
                    "url": "https:\/\/cdn.example.com\/hls\/master.m3u8?token=abc\u0026v=1"
                };
            </script>
            <video src="/media/demo.mp4">
                <source src="//cdn.example.com/fallback.webm" type="video/webm">
            </video>
        </body>
        </html>
        """#

        let results = Sniffer.extractFromHTML(html, pageURL: pageURL)
        XCTAssertEqual(results.count, 3)

        // HLS 优先级最高
        XCTAssertEqual(results[0].kind, .hls)
        XCTAssertEqual(results[0].url, "https://cdn.example.com/hls/master.m3u8?token=abc&v=1")
        XCTAssertEqual(results[0].title, "测试视频 & 片段")
        XCTAssertEqual(results[0].referer, pageURL.absoluteString)

        let urls = results.map(\.url)
        XCTAssertTrue(urls.contains("https://video.example.com/media/demo.mp4"))
        XCTAssertTrue(urls.contains("https://cdn.example.com/fallback.webm"))
        XCTAssertFalse(urls.contains { $0.hasSuffix(".ts") || $0.hasSuffix(".png") })
    }

    func testShouldFallbackToSniffer() {
        XCTAssertTrue(Sniffer.shouldFallbackToSniffer(forError: "ERROR: Unsupported URL: https://example.com/v/1"))
        XCTAssertTrue(Sniffer.shouldFallbackToSniffer(forError: "ERROR: [generic] page: No video formats found!"))
        XCTAssertFalse(Sniffer.shouldFallbackToSniffer(forError: "ERROR: HTTP Error 403: Forbidden"))
        XCTAssertFalse(Sniffer.shouldFallbackToSniffer(forError: "YouTube 等国外站点需要本地代理（Clash 等）。"))
        XCTAssertFalse(Sniffer.shouldFallbackToSniffer(forError: "ERROR: This video is DRM protected"))
    }

    // MARK: - 离线端到端集成：本地 HTTP 服务器 → 嗅探 → DirectDownloader 落盘

    func testSnifferAndDirectDownloaderEndToEndOffline() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoGrab-Phase0Test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = Data((0..<8192).map { UInt8($0 % 251) })
        let mediaPath = tempDir.appendingPathComponent("sample.mp4")
        try payload.write(to: mediaPath)

        // 启动仅绑定 127.0.0.1:0 的临时本地 HTTP 服务器，并在 stdout 第一行打印端口号
        let serverScript = #"""
        import http.server, os, sys

        media_bytes = open(sys.argv[1], 'rb').read()

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path == '/watch':
                    html = b'<html><head><title>Local Demo</title></head><body><video src="/sample.mp4"></video></body></html>'
                    self.send_response(200)
                    self.send_header('Content-Type', 'text/html; charset=utf-8')
                    self.send_header('Content-Length', str(len(html)))
                    self.end_headers()
                    self.wfile.write(html)
                elif self.path == '/sample.mp4':
                    rng = self.headers.get('Range')
                    if rng == 'bytes=0-':
                        self.send_response(206)
                        self.send_header('Content-Range', f'bytes 0-{len(media_bytes)-1}/{len(media_bytes)}')
                    else:
                        self.send_response(200)
                    self.send_header('Content-Type', 'video/mp4')
                    self.send_header('Content-Length', str(len(media_bytes)))
                    self.end_headers()
                    self.wfile.write(media_bytes)
                else:
                    self.send_response(404)
                    self.end_headers()
            def log_message(self, format, *args):
                pass

        srv = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        print(srv.server_address[1], flush=True)
        srv.serve_forever()
        """#

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", serverScript, mediaPath.path]
        let stdout = Pipe()
        proc.standardOutput = stdout
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        defer { if proc.isRunning { proc.terminate() } }

        let portLine = await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            DispatchQueue.global().async {
                var buf = Data()
                let h = stdout.fileHandleForReading
                while true {
                    let chunk = h.availableData
                    if chunk.isEmpty { break }
                    buf.append(chunk)
                    if let idx = buf.firstIndex(of: 0x0A) {
                        let line = String(data: buf.subdata(in: 0..<idx), encoding: .utf8) ?? ""
                        cont.resume(returning: line.trimmingCharacters(in: .whitespacesAndNewlines))
                        return
                    }
                }
                cont.resume(returning: "")
            }
        }
        let port = try XCTUnwrap(Int(portLine), "应成功启动临时 HTTP 服务器")

        let watchURL = URL(string: "http://127.0.0.1:\(port)/watch")!
        let sniffedResult = await Sniffer.sniff(url: watchURL, timeoutSeconds: 5)
        let sniffed = try XCTUnwrap(sniffedResult)
        XCTAssertEqual(sniffed.kind, .direct)
        XCTAssertEqual(sniffed.url, "http://127.0.0.1:\(port)/sample.mp4")
        XCTAssertEqual(sniffed.title, "Local Demo")

        let dest = tempDir.appendingPathComponent("downloaded.mp4")
        let downloadedExp = expectation(description: "DirectDownloader 下载完成")
        let dd = DirectDownloader(
            referer: sniffed.referer,
            headers: ["User-Agent": sniffed.userAgent],
            dest: dest,
            audioFFmpeg: nil,
            forceDirectConnection: true
        )
        dd.start(url: sniffed.url, onProgress: { _, _ in }) { result in
            if case .success(let name) = result {
                XCTAssertEqual(name, "downloaded.mp4")
            } else {
                XCTFail("嗅探直链下载应成功：\(result)")
            }
            downloadedExp.fulfill()
        }
        await fulfillment(of: [downloadedExp], timeout: 5)

        let saved = try Data(contentsOf: dest)
        XCTAssertEqual(saved, payload)
    }
}
