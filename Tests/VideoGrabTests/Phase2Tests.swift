import XCTest
@testable import VideoGrab

final class Phase2Tests: XCTestCase {

    // MARK: - 真实格式解析、编码偏好与防覆盖命名

    func testParseProbeJSONExtractsFormatsHDRAndFiltersStoryboard() throws {
        let json = #"""
        {
          "title": "Demo 4K HDR",
          "uploader": "Creator",
          "duration": 125.0,
          "formats": [
            {"format_id": "sb0", "ext": "mhtml", "vcodec": "none", "acodec": "none", "format_note": "storyboard"},
            {"format_id": "140", "ext": "m4a", "vcodec": "none", "acodec": "mp4a.40.2", "tbr": 128.0, "filesize": 2000000},
            {"format_id": "137", "ext": "mp4", "vcodec": "avc1.640028", "acodec": "none", "width": 1920, "height": 1080, "fps": 60, "tbr": 4200.0, "filesize": 65000000},
            {"format_id": "337", "ext": "mp4", "vcodec": "av01.0.12M.10", "acodec": "none", "width": 3840, "height": 2160, "fps": 60, "tbr": 18000.0, "filesize_approx": 280000000, "dynamic_range": "HDR10"}
          ]
        }
        """#

        let probe = try XCTUnwrap(MediaFormatParser.parseProbeJSON(Data(json.utf8)))
        XCTAssertEqual(probe.title, "Demo 4K HDR")
        XCTAssertEqual(probe.formats.count, 3, "mhtml storyboard 必须被过滤")

        let top = probe.formats[0]
        XCTAssertEqual(top.id, "337")
        XCTAssertEqual(top.resolutionLabel, "2160p60")
        XCTAssertEqual(top.codecLabel, "AV1")
        XCTAssertTrue(top.isHDR)
        XCTAssertTrue(top.isVideoOnly)

        let f1080 = probe.formats[1]
        XCTAssertEqual(f1080.codecLabel, "H.264")
        XCTAssertFalse(f1080.isHDR)

        let audio = probe.formats[2]
        XCTAssertTrue(audio.isAudioOnly)
        XCTAssertEqual(audio.codecLabel, "AAC")
    }

    func testCodecPreferenceArgsAndNonOverwritingOutputTemplates() {
        XCTAssertEqual(
            MediaFormatParser.ytDlpFormatArgs(quality: .p1080, codecPreference: .compatible, selectedFormat: nil),
            ["-f", "bv*[height<=1080]+ba/b[height<=1080]", "--merge-output-format", "mp4", "-S", "vcodec:h264,acodec:aac,ext:mp4:m4a"]
        )
        XCTAssertEqual(
            MediaFormatParser.ytDlpFormatArgs(quality: .best, codecPreference: .compact, selectedFormat: nil),
            ["-f", "bv*+ba/b", "--merge-output-format", "mp4", "-S", "vcodec:av01,vcodec:h265,vcodec:vp9"]
        )

        let fmt1080 = MediaFormat(
            id: "137", ext: "mp4", vcodec: "avc1", acodec: "none",
            width: 1920, height: 1080, fps: 30, tbrKbps: 3000, filesizeBytes: nil,
            dynamicRange: nil, formatNote: nil, isAudioOnly: false, isVideoOnly: true
        )
        let fmt720 = MediaFormat(
            id: "136", ext: "mp4", vcodec: "avc1", acodec: "none",
            width: 1280, height: 720, fps: 30, tbrKbps: 1500, filesizeBytes: nil,
            dynamicRange: nil, formatNote: nil, isAudioOnly: false, isVideoOnly: true
        )
        XCTAssertEqual(
            MediaFormatParser.ytDlpFormatArgs(quality: .best, codecPreference: .quality, selectedFormat: fmt1080),
            ["-f", "137+ba/b", "--merge-output-format", "mp4"]
        )

        let dir = URL(fileURLWithPath: "/tmp/downloads", isDirectory: true)
        let out1080 = MediaFormatParser.outputTemplate(saveDir: dir, quality: .best, selectedFormat: fmt1080)
        let out720 = MediaFormatParser.outputTemplate(saveDir: dir, quality: .best, selectedFormat: fmt720)
        let outAudio = MediaFormatParser.outputTemplate(saveDir: dir, quality: .audio, selectedFormat: nil)
        XCTAssertNotEqual(out1080, out720)
        XCTAssertNotEqual(out1080, outAudio)
        XCTAssertNotEqual(MediaFormatParser.directQualityTag(quality: .p1080, selectedFormat: nil),
                          MediaFormatParser.directQualityTag(quality: .p720, selectedFormat: nil))
    }

    // MARK: - 合集 / 播放列表识别与解析

    func testPlaylistDetectionAndFlatPlaylistParsing() throws {
        XCTAssertTrue(PlaylistDetector.looksLikeCollection(URL(string: "https://www.youtube.com/playlist?list=PL12345")!))
        XCTAssertTrue(PlaylistDetector.looksLikeCollection(URL(string: "https://www.youtube.com/@mkbhd/videos")!))
        XCTAssertTrue(PlaylistDetector.looksLikeCollection(URL(string: "https://space.bilibili.com/12345/favlist")!))
        XCTAssertFalse(PlaylistDetector.looksLikeCollection(URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!))

        let playlistJSON = #"""
        {
          "title": "合集演示",
          "entries": [
            {"id": "abc123", "title": "第一集", "duration": 95},
            {"id": "def456", "title": "第二集", "url": "https://www.youtube.com/watch?v=def456", "duration": 180}
          ]
        }
        """#
        let base = URL(string: "https://www.youtube.com/playlist?list=PL123")!
        let parsed = try XCTUnwrap(MediaFormatParser.parseProbeJSON(Data(playlistJSON.utf8), fallbackBaseURL: base))
        XCTAssertEqual(parsed.entries.count, 2)
        XCTAssertEqual(parsed.entries[0].url, "https://www.youtube.com/watch?v=abc123")
        XCTAssertEqual(parsed.entries[0].durationLabel, "01:35")
        XCTAssertEqual(parsed.entries[1].url, "https://www.youtube.com/watch?v=def456")
    }

    // MARK: - 图文原图解析与离线批量下载

    func testGalleryParsersAndOriginalImageUpgrades() throws {
        XCTAssertEqual(
            GalleryResolver.upgradeXiaohongshuImageToOriginal("http://sns-webpic-qc.xhscdn.com/2026/abc!nd_dft_wlteh_webp_3"),
            "https://sns-webpic-qc.xhscdn.com/2026/abc"
        )
        XCTAssertEqual(
            GalleryResolver.upgradeXImageToOriginal("https://pbs.twimg.com/media/Fabc123?format=jpg&name=small"),
            "https://pbs.twimg.com/media/Fabc123?format=jpg&name=orig"
        )

        let xhsHTML = #"""
        <html><head><title>秋日随拍 - 小红书</title></head><body>
        <script>
        window.__INITIAL_STATE__ = {"note":{"user":{"nickname":"摄影师A"},"imageList":[
          {"urlDefault":"http:\/\/sns-webpic.xhscdn.com\/img1!nd_dft_wgth_jpg_3","stream":{"h264":[{"masterUrl":"https:\/\/sns-video.xhscdn.com\/live1.mp4"}]}},
          {"urlDefault":"https:\/\/sns-webpic.xhscdn.com\/img2?imageView2\/2\/w\/1080"}
        ]}}
        </script>
        </body></html>
        """#
        let xhsPost = try XCTUnwrap(GalleryResolver.parseHTML(xhsHTML, pageURL: URL(string: "https://www.xiaohongshu.com/explore/123")!))
        XCTAssertEqual(xhsPost.images.count, 2)
        XCTAssertEqual(xhsPost.images[0].originalURL, "https://sns-webpic.xhscdn.com/img1")
        XCTAssertTrue(xhsPost.images[0].isLivePhoto)
        XCTAssertEqual(xhsPost.images[0].liveVideoURL, "https://sns-video.xhscdn.com/live1.mp4")
        XCTAssertEqual(xhsPost.images[1].originalURL, "https://sns-webpic.xhscdn.com/img2")
        XCTAssertFalse(xhsPost.images[1].isLivePhoto)

        let xHTML = #"<html><head><meta property="og:title" content="X 多图"></head><body><img src="https://pbs.twimg.com/media/AAA111?format=png&name=medium"><img src="https://pbs.twimg.com/media/BBB222?format=jpg&name=small"></body></html>"#
        let xPost = try XCTUnwrap(GalleryResolver.parseHTML(xHTML, pageURL: URL(string: "https://x.com/user/status/1")!))
        XCTAssertEqual(xPost.images.count, 2)
        XCTAssertTrue(xPost.images[0].originalURL.contains("name=orig"))

        let igHTML = #"<html><body>{"display_url":"https:\/\/scontent.cdninstagram.com\/v\/pic1.jpg?_nc=1"}</body></html>"#
        let igPost = try XCTUnwrap(GalleryResolver.parseHTML(igHTML, pageURL: URL(string: "https://www.instagram.com/p/XYZ/")!))
        XCTAssertEqual(igPost.images.count, 1)
        XCTAssertEqual(igPost.images[0].originalURL, "https://scontent.cdninstagram.com/v/pic1.jpg?_nc=1")
    }

    func testGalleryDownloadImagesEndToEndOffline() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoGrab-Phase2Gallery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let serverScript = #"""
        import http.server, sys

        class H(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path == '/img1.jpg':
                    body = b'\xff\xd8\xff\xe0IMAGE1'
                    self.send_response(200)
                    self.send_header('Content-Type', 'image/jpeg')
                    self.send_header('Content-Length', str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                elif self.path == '/live1.mp4':
                    body = b'MP4LIVE'
                    self.send_response(200)
                    self.send_header('Content-Type', 'video/mp4')
                    self.send_header('Content-Length', str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                else:
                    self.send_response(404)
                    self.end_headers()
            def log_message(self, *a):
                pass

        srv = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H)
        print(srv.server_address[1], flush=True)
        srv.serve_forever()
        """#

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", serverScript]
        let stdout = Pipe()
        proc.standardOutput = stdout
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        defer { if proc.isRunning { proc.terminate() } }

        let portStr = await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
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
        let port = try XCTUnwrap(Int(portStr))

        let img = GalleryImage(
            id: "0", index: 1,
            previewURL: "http://127.0.0.1:\(port)/img1.jpg",
            originalURL: "http://127.0.0.1:\(port)/img1.jpg",
            isLivePhoto: true,
            liveVideoURL: "http://127.0.0.1:\(port)/live1.mp4"
        )
        let saved = try await GalleryResolver.downloadImages(
            [img],
            title: "测试图集",
            referer: "http://127.0.0.1:\(port)/",
            saveDir: tempDir,
            proxyURL: nil,
            forceDirect: true,
            onProgress: { _, _ in }
        )
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(try Data(contentsOf: saved[0]), Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data("IMAGE1".utf8))
        let liveFile = saved[0].deletingLastPathComponent().appendingPathComponent("01-live.mp4")
        XCTAssertEqual(try Data(contentsOf: liveFile), Data("MP4LIVE".utf8))
    }

    // MARK: - Deno 版本锁定与校验

    func testDenoPinnedSpecsAndChecksumVerification() {
        let arm = DenoRuntimeManager.assetForCurrentArch(isArm64: true)
        XCTAssertEqual(arm.version, "v2.9.9")
        XCTAssertTrue(arm.url.absoluteString.contains("aarch64-apple-darwin.zip"))
        XCTAssertEqual(arm.sha256.count, 64)

        let x64 = DenoRuntimeManager.assetForCurrentArch(isArm64: false)
        XCTAssertTrue(x64.url.absoluteString.contains("x86_64-apple-darwin.zip"))
        XCTAssertEqual(x64.sha256.count, 64)

        let sample = Data("hello deno".utf8)
        let digest = DenoRuntimeManager.sha256Hex(of: sample)
        XCTAssertTrue(DenoRuntimeManager.verifyArchive(sample, expectedSHA256: digest))
        XCTAssertFalse(DenoRuntimeManager.verifyArchive(Data("tampered".utf8), expectedSHA256: digest))
    }

    // MARK: - 失败分类可读化

    func testDownloadErrorClassifierCoversAllCategories() {
        let drm = DownloadErrorClassifier.classify("Vimeo 视频现受 DRM 加密保护，暂不支持下载。")
        XCTAssertEqual(drm.category, .drmProtected)
        XCTAssertNil(drm.primaryAction)

        let deno = DownloadErrorClassifier.classify("WARNING: [youtube] nsig extraction failed: deno missing")
        XCTAssertEqual(deno.primaryAction, .installDeno)

        let proxy = DownloadErrorClassifier.classify("YouTube 等国外站点需要本地代理（Clash 等）。")
        XCTAssertEqual(proxy.category, .needsProxy)
        XCTAssertEqual(proxy.primaryAction, .retry)

        let geo = DownloadErrorClassifier.classify("ERROR: Video unavailable. This video is not available in your country")
        XCTAssertEqual(geo.category, .geoRestricted)

        let loginOff = DownloadErrorClassifier.classify("ERROR: Sign in to confirm you're not a bot. Use --cookies", chromeFallbackEnabled: false)
        XCTAssertEqual(loginOff.category, .needsLogin)
        XCTAssertEqual(loginOff.primaryAction, .enableChromeAndRetry)
        XCTAssertEqual(loginOff.secondaryAction, .openAccounts)

        let loginOn = DownloadErrorClassifier.classify("ERROR: Sign in to confirm you're not a bot. Use --cookies", chromeFallbackEnabled: true)
        XCTAssertEqual(loginOn.category, .needsLogin)
        XCTAssertEqual(loginOn.primaryAction, .retry)
        XCTAssertEqual(loginOn.secondaryAction, .openAccounts)

        let keychain = DownloadErrorClassifier.classify("WARNING: find-generic-password failed\nERROR: Sign in to confirm you're not a bot", chromeFallbackEnabled: true)
        XCTAssertEqual(keychain.category, .needsLogin)
        XCTAssertEqual(keychain.title, "未能读取 Chrome 钥匙串授权")

        let tcc = DownloadErrorClassifier.classify("PermissionError: Operation not permitted: '~/Library/Application Support/Google/Chrome'", chromeFallbackEnabled: true)
        XCTAssertEqual(tcc.category, .needsLogin)
        XCTAssertEqual(tcc.title, "需要开启「完全磁盘访问权限」才能读 Chrome")
        XCTAssertEqual(tcc.primaryAction, .openFullDiskAccess)
        XCTAssertEqual(tcc.secondaryAction, .retry)
        XCTAssertEqual(tcc.tertiaryAction, .openAccounts)

        let rate = DownloadErrorClassifier.classify("ERROR: HTTP Error 403: Forbidden")
        XCTAssertEqual(rate.category, .rateLimited)
        XCTAssertEqual(rate.primaryAction, .updateCore)

        let fallback = DownloadErrorClassifier.classify("ERROR: Something unexpected happened")
        XCTAssertEqual(fallback.category, .extractionFailed)
    }

    func testYouTubeCookieRecordAllowsGoogleAndYouTubeDomains() throws {
        let input = [
            ".youtube.com\tTRUE\t/\tTRUE\t0\tLOGIN_INFO\tytval",
            ".google.com\tTRUE\t/\tTRUE\t0\tSID\tgval",
            ".evil.com\tTRUE\t/\tTRUE\t0\tbad\tnope",
        ].joined(separator: "\n")
        let parsed = try LoginRecord.parse(input, site: .youtube)
        XCTAssertTrue(parsed.contains("LOGIN_INFO"))
        XCTAssertTrue(parsed.contains("SID"))
        XCTAssertFalse(parsed.contains("evil.com"))
    }

    @MainActor
    func testEnableChromeAndRetryTurnsOnChromeFallback() {
        let defaults = UserDefaults.standard
        let key = "VideoGrab.chromeFallback"
        let hadPrior = defaults.object(forKey: key) != nil
        let prior = defaults.object(forKey: key)
        defer {
            if hadPrior {
                defaults.set(prior, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        defaults.set(false, forKey: key)
        let state = AppState(forTesting: true)
        state.performErrorAction(.enableChromeAndRetry)
        XCTAssertTrue(defaults.bool(forKey: key))
    }
}
