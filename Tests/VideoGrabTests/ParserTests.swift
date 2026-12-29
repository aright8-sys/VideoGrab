import SQLite3
import XCTest
@testable import VideoGrab

// 站点改版最容易坏的就是这些纯函数解析器——这里全部用真实样例钉住行为。
final class ParserTests: XCTestCase {

    // MARK: - 站点域名匹配（后缀精确，防伪装域名）

    func testDomainSuffixMatching() {
        XCTAssertTrue(Sites.isVimeo("vimeo.com"), "裸域名应命中")
        XCTAssertTrue(Sites.isVimeo("player.vimeo.com"), "子域名应命中")
        XCTAssertFalse(Sites.isVimeo("vimeo.com.evil.com"), "假后缀域名不得命中")
        XCTAssertTrue(Sites.isBilibili("www.bilibili.com"))
        XCTAssertTrue(Sites.isBilibili("b23.tv"), "短链应命中")
        XCTAssertFalse(Sites.isBilibili("bilibili.com.evil.com"), "假后缀域名不得命中（会被强制直连）")
        XCTAssertFalse(Sites.isBilibili("evil-bilibili.com"), "前缀伪装不得命中（旧 contains 实现的缺陷）")
        XCTAssertTrue(Sites.isCNHost("www.xiaohongshu.com"), "国内站识别→直连")
        XCTAssertFalse(Sites.isCNHost("youtube.com"))
        XCTAssertTrue(Sites.isYouTube("www.youtube.com"))
        XCTAssertTrue(Sites.isYouTube("youtu.be"))
        XCTAssertFalse(Sites.isYouTube("youtube.com.evil.com"))
    }

    func testNeedsCookies() {
        XCTAssertTrue(Sites.needsCookies("www.bilibili.com"))
        XCTAssertTrue(Sites.needsCookies("xiaohongshu.com"))
        XCTAssertTrue(Sites.needsCookies("instagram.com"))
        XCTAssertTrue(Sites.needsCookies("youtube.com"))
        XCTAssertTrue(Sites.needsCookies("www.youtube.com"))
        XCTAssertTrue(Sites.needsCookies("youtu.be"))
        XCTAssertTrue(Sites.needsCookies("x.com"))
        XCTAssertTrue(Sites.needsCookies("twitter.com"))
        XCTAssertTrue(Sites.needsCookies("douyin.com"))
        XCTAssertTrue(Sites.needsCookies("kuaishou.com"))
        XCTAssertFalse(Sites.needsCookies("vimeo.com"))
        XCTAssertFalse(Sites.needsCookies("example.com"))
        XCTAssertFalse(Sites.needsCookies("youtube.com.evil.com"))
    }

    func testChromeBrowserSpecPicksProfileLoggedIntoYouTube() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vg-chrome-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        XCTAssertEqual(Downloader.chromeAccessState(forHost: "www.youtube.com", chromeRoot: root), .notInstalled)
        XCTAssertEqual(Downloader.chromeBrowserSpec(forHost: "www.youtube.com", chromeRoot: root), "chrome")

        func writeCookiesDB(profile: String, rows: [(host: String, name: String, expiresUTC: Int64)], modifiedAt: Date) throws {
            let dir = root.appendingPathComponent(profile, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let dbURL = dir.appendingPathComponent("Cookies")
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
            defer { sqlite3_close(db) }
            XCTAssertEqual(
                sqlite3_exec(db, "CREATE TABLE cookies (host_key TEXT, name TEXT, expires_utc INTEGER)", nil, nil, nil),
                SQLITE_OK
            )
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO cookies (host_key, name, expires_utc) VALUES (?, ?, ?)", -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for row in rows {
                sqlite3_reset(stmt)
                sqlite3_bind_text(stmt, 1, row.host, -1, transient)
                sqlite3_bind_text(stmt, 2, row.name, -1, transient)
                sqlite3_bind_int64(stmt, 3, row.expiresUTC)
                XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
            }
            try fm.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: dbURL.path)
        }

        let futureChromeUTC = Int64((Date().timeIntervalSince1970 + 86400 + 11_644_473_600) * 1_000_000)
        try writeCookiesDB(
            profile: "Default",
            rows: [
                (".youtube.com", "LOGIN_INFO", futureChromeUTC),
                (".youtube.com", "__Secure-3PAPISID", futureChromeUTC),
            ],
            modifiedAt: Date().addingTimeInterval(-3600)
        )
        // Single profile falls back to generic "chrome".
        XCTAssertEqual(Downloader.chromeAccessState(forHost: "www.youtube.com", chromeRoot: root), .readable(spec: "chrome"))
        XCTAssertEqual(Downloader.chromeBrowserSpec(forHost: "www.youtube.com", chromeRoot: root), "chrome")

        // Adding a newer profile without YouTube login cookies must still pick Default.
        try writeCookiesDB(
            profile: "Profile 1",
            rows: [(".youtube.com", "VISITOR_INFO1_LIVE", futureChromeUTC)],
            modifiedAt: Date()
        )
        XCTAssertEqual(Downloader.chromeAccessState(forHost: "www.youtube.com", chromeRoot: root), .readable(spec: "chrome:Default"))
        XCTAssertEqual(Downloader.chromeBrowserSpec(forHost: "www.youtube.com", chromeRoot: root), "chrome:Default")
    }

    // MARK: - 剪贴板链接识别

    func testFirstURLCutsCJKTextGluedToLink() {
        XCTAssertEqual(Sites.firstURL(in: "看看这个 https://vimeo.com/839105735。很好看"),
                       "https://vimeo.com/839105735", "链接后紧跟中文句号+文字应截断")
        XCTAssertEqual(Sites.firstURL(in: "链接https://www.bilibili.com/video/BV1xx411c7mD这是标题"),
                       "https://www.bilibili.com/video/BV1xx411c7mD", "无空格粘连也应截断")
    }

    func testFirstURLKeepsLegalPunctuation() {
        XCTAssertEqual(Sites.firstURL(in: "see https://en.wikipedia.org/wiki/Foo_(bar) here"),
                       "https://en.wikipedia.org/wiki/Foo_(bar)", "括号是合法 URL 结尾，保留")
        XCTAssertEqual(Sites.firstURL(in: "https://x.com/a_b?s=20"), "https://x.com/a_b?s=20", "查询参数不动")
        XCTAssertEqual(Sites.firstURL(in: "end https://vimeo.com/123."),
                       "https://vimeo.com/123", "英文句点结尾剪掉")
    }

    func testFirstURLPicksFirstAndRejectsNone() {
        XCTAssertEqual(Sites.firstURL(in: "a https://a.com/1 b https://b.com/2"),
                       "https://a.com/1", "取第一个")
        XCTAssertNil(Sites.firstURL(in: "没有链接的文本"))
    }

    func testAllURLsExtractsDedupesAndKeepsOrder() {
        let text = """
        https://vimeo.com/1
        看看 https://youtu.be/abc 还有 https://vimeo.com/1
        https://www.bilibili.com/video/BV1xx411c7mD。
        """
        XCTAssertEqual(Sites.allURLs(in: text), [
            "https://vimeo.com/1",
            "https://youtu.be/abc",
            "https://www.bilibili.com/video/BV1xx411c7mD",
        ])
    }

    // MARK: - 版本比较与更新包校验

    func testCompareVersions() {
        XCTAssertEqual(UpdateChecker.compare("2.10.0", "2.9.1"), .orderedDescending)
        XCTAssertEqual(UpdateChecker.compare("2.3", "2.3.0"), .orderedSame)
        XCTAssertEqual(UpdateChecker.compare("2.2.9", "2.3.0"), .orderedAscending)
        XCTAssertEqual(UpdateChecker.compare("2.3.1", "2.3.0"), .orderedDescending)
    }

    func testParseDigestAndTrustedZipURL() {
        XCTAssertEqual(UpdateChecker.parseDigest("sha256:8a10f252e4e6d0384a69dd911d3206ae4fbb1288a478a606f48d90e2d3c1b87a"),
                       "8a10f252e4e6d0384a69dd911d3206ae4fbb1288a478a606f48d90e2d3c1b87a")
        XCTAssertNil(UpdateChecker.parseDigest("md5:abc"), "非 sha256 拒绝")
        XCTAssertNil(UpdateChecker.parseDigest("sha256:xyz"), "非 hex 拒绝")

        let ok = URL(string: "https://github.com/aright8-sys/VideoGrab/releases/download/v2.4.0/VideoGrab.zip")!
        XCTAssertTrue(UpdateChecker.isTrustedZipURL(ok))
        XCTAssertFalse(UpdateChecker.isTrustedZipURL(URL(string: "https://github.com/aright8-sys/VideoGrab/releases/latest/download/VideoGrab.zip")!))
        XCTAssertFalse(UpdateChecker.isTrustedZipURL(URL(string: "https://evil.example/VideoGrab.zip")!))
        XCTAssertFalse(UpdateChecker.isTrustedZipURL(URL(string: "http://github.com/aright8-sys/VideoGrab/releases/download/v2.4.0/VideoGrab.zip")!))
    }

    func testParseReleaseJSONRequiresHigherVersionAndPinnedAsset() {
        let json: [String: Any] = [
            "tag_name": "v9.9.9",
            "html_url": "https://github.com/aright8-sys/VideoGrab/releases/tag/v9.9.9",
            "body": "notes",
            "assets": [[
                "name": "VideoGrab.zip",
                "browser_download_url": "https://github.com/aright8-sys/VideoGrab/releases/download/v9.9.9/VideoGrab.zip",
                "digest": "sha256:8a10f252e4e6d0384a69dd911d3206ae4fbb1288a478a606f48d90e2d3c1b87a",
            ]],
        ]
        if case .available(let r) = UpdateChecker.parse(json, current: "2.3.0") {
            XCTAssertEqual(r.version, "9.9.9")
            XCTAssertTrue(r.canAutoUpdate)
            XCTAssertEqual(r.sha256, "8a10f252e4e6d0384a69dd911d3206ae4fbb1288a478a606f48d90e2d3c1b87a")
        } else {
            XCTFail("应解析为有新版本")
        }

        if case .upToDate = UpdateChecker.parse(json, current: "9.9.9") {} else {
            XCTFail("同版本应为已是最新")
        }

        var noDigest = json
        noDigest["assets"] = [[
            "name": "VideoGrab.zip",
            "browser_download_url": "https://github.com/aright8-sys/VideoGrab/releases/download/v9.9.9/VideoGrab.zip",
        ]]
        if case .available(let r) = UpdateChecker.parse(noDigest, current: "2.3.0") {
            XCTAssertFalse(r.canAutoUpdate, "没有 digest 只能走网页下载")
        } else {
            XCTFail("无 digest 仍应提示有新版本")
        }
    }

    // MARK: - yt-dlp 输出解析

    func testParsePercent() throws {
        XCTAssertEqual(try XCTUnwrap(Downloader.parsePercent("[download]   5.2% of   19.31MiB at  1.20MiB/s")),
                       0.052, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(Downloader.parsePercent("[download] 100.0% of 512.00MiB")),
                       1.0, accuracy: 1e-9)
        XCTAssertNil(Downloader.parsePercent("[info] Downloading video thumbnail 1 of 3"), "非下载行不误报")
        XCTAssertNil(Downloader.parsePercent(""), "空行安全")
    }

    func testParseDestination() {
        XCTAssertEqual(Downloader.parseDestination(#"[download] Destination: /Users/x/Movies/视频 名.mp4"#),
                       "视频 名.mp4", "含空格/中文文件名完整保留到末段")
        XCTAssertEqual(Downloader.parseDestination(#"[Merger] Merging formats into "/tmp/a b.mp4""#),
                       "a b.mp4", "Merger 行取引号内路径末段")
        XCTAssertNil(Downloader.parseDestination("[download] Got error: HTTP Error 403"), "非目标行返回 nil")
    }

    @MainActor
    func testDownloadRetriesMediaForbiddenWithTheSameArguments() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: marker) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", """
            if [ ! -e "$1" ]; then
                touch "$1" || exit 2
                printf 'ERROR: unable to download video data: HTTP Error 403: Forbidden' >&2
                exit 1
            fi
            printf '[Merger] Merging formats into "%s"\\n' "$2"
            """, "yt-dlp", marker.path, "Axolotl.mp4"]

        let finished = expectation(description: "成功重试并返回合并后的文件名")
        let downloader = Downloader()
        downloader.runDownload(process, retryOnForbidden: true, onProgress: { _, _ in }) { result in
            if case .success(let name) = result {
                XCTAssertEqual(name, "Axolotl.mp4")
            } else {
                XCTFail("媒体 403 后应重新启动下载")
            }
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)
    }

    @MainActor
    func testDownloadRetriesOn403BeforeAbortLineAndPreservesCookieWarning() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: marker) }
        let process403 = Process()
        process403.executableURL = URL(fileURLWithPath: "/bin/sh")
        process403.arguments = ["-c", """
            if [ ! -e "$1" ]; then
                touch "$1" || exit 2
                printf 'ERROR: unable to download video data: HTTP Error 403: Forbidden\\n' >&2
                printf 'ERROR: aborting due to --abort-on-unavailable-fragments\\n' >&2
                exit 1
            fi
            printf '[Merger] Merging formats into "%s"\\n' "$2"
            """, "yt-dlp", marker.path, "Recovered.mp4"]

        let retryExp = expectation(description: "403 在后续 abort ERROR 覆盖后仍应触发重试")
        let downloader = Downloader()
        downloader.runDownload(process403, retryOnForbidden: true, onProgress: { _, _ in }) { result in
            if case .success(let name) = result {
                XCTAssertEqual(name, "Recovered.mp4")
            } else {
                XCTFail("应成功重试并返回文件名，实际：\(result)")
            }
            retryExp.fulfill()
        }
        await fulfillment(of: [retryExp], timeout: 5)

        let warnProc = Process()
        warnProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        warnProc.arguments = ["-c", """
            printf 'WARNING: find-generic-password failed\\n' >&2
            printf 'ERROR: Sign in to confirm you are not a bot\\n' >&2
            exit 1
            """]
        let warnExp = expectation(description: "保留钥匙串告警")
        downloader.runDownload(warnProc, retryOnForbidden: false, onProgress: { _, _ in }) { result in
            if case .failure(let msg) = result {
                XCTAssertTrue(msg.contains("Chrome Keychain access failed"), msg)
                XCTAssertTrue(msg.contains("Sign in"), msg)
                XCTAssertEqual(
                    DownloadErrorClassifier.classify(msg, chromeFallbackEnabled: true).title,
                    "未能读取 Chrome 钥匙串授权"
                )
            } else {
                XCTFail("应返回包含告警的失败信息")
            }
            warnExp.fulfill()
        }
        await fulfillment(of: [warnExp], timeout: 5)
    }

    // MARK: - 新片场解析

    func testXinpianchangArticleID() {
        XCTAssertEqual(XinpianchangResolver.articleID(from: "https://www.xinpianchang.com/a13456789?from=user"),
                       "13456789", "从 /aN 路径取数字 id")
        XCTAssertEqual(XinpianchangResolver.articleID(from: "https://www.xinpianchang.com/a13902629?"),
                       "13902629", "支持末尾空查询参数")
        XCTAssertEqual(XinpianchangResolver.articleID(from: "https://h5.xinpianchang.com/article/index.html?id=13902629"),
                       "13902629", "支持 H5 分享链接")
        XCTAssertEqual(XinpianchangResolver.articleID(from: "https://app.xinpianchang.com/article/13902629"),
                       "13902629", "支持旧 /article/N 路径")
        XCTAssertNil(XinpianchangResolver.articleID(from: "https://www.xinpianchang.com/videos"), "非文章页 nil")
    }

    func testXinpianchangExtractVidAppKeyPrefersMainVideoBlock() {
        let html = #"{"video":{"isNewModServer":true,"appKey":"k123","type":1,"vid":"abc123DEF"},"others":[{"video":{"vid":"zzz","appKey":"kk"}}]}"#
        let got = XinpianchangResolver.extractVidAppKey(html)
        XCTAssertEqual(got?.vid, "abc123DEF", "只认主作品 video 块，不吃 others 推荐位")
        XCTAssertEqual(got?.appKey, "k123")
        XCTAssertNil(XinpianchangResolver.extractVidAppKey("<html>无视频数据</html>"))
    }

    func testXinpianchangExtractsNextDataTokenAndMediaURL() throws {
        let html = """
        <!DOCTYPE html><html><body>
        <script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"detail":{"video":{"vid":"bKG8QdRX2zBwRJMy","appKey":"61a2f329348b3bf77","token":"v3.abc.def","expiredAt":1798270000}}}}}</script>
        </body></html>
        """
        let auth = try XCTUnwrap(XinpianchangResolver.extractVidAppKey(html))
        XCTAssertEqual(auth.vid, "bKG8QdRX2zBwRJMy")
        XCTAssertEqual(auth.appKey, "61a2f329348b3bf77")
        XCTAssertEqual(auth.token, "v3.abc.def")
        XCTAssertEqual(auth.expiredAt, "1798270000")

        let url = try XCTUnwrap(XinpianchangResolver.mediaAPIURL(for: auth))
        let comps = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(comps.host, "mod-api.xinpianchang.com")
        XCTAssertEqual(comps.path, "/mod/api/v2/media/bKG8QdRX2zBwRJMy")
        let query = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["appKey"], "61a2f329348b3bf77")
        XCTAssertEqual(query["token"], "v3.abc.def")
        XCTAssertEqual(query["expiredAt"], "1798270000")
    }

    func testXinpianchangPickMP4RespectsQualityCapAndEmptyURL() throws {
        let json = """
        {"data":{"title":"测试标题","duration":61,"resource":{"progressive":[
            {"resourceId":101,"profile":"高清 1080p","height":"1080","width":"1920","url":""},
            {"resourceId":102,"profile":"标清 720p","height":"720","width":"1280","bitrate":739612,"fps":"25/1","codecName":"h264 / aac","filesize":6234171,"url":"https://cdn/u720.mp4"},
            {"resourceId":103,"profile":"流畅 360p","height":360,"width":640,"bitrate":158942,"fps":"25/1","codecName":"h264 / aac","filesize":1234567,"url":"https://cdn/u360.mp4"}]}}}
        """
        let data = Data(json.utf8)
        XCTAssertEqual(XinpianchangResolver.pickMP4(data, quality: .p720)?.mp4,
                       "https://cdn/u720.mp4", "会员专享(url 空)的高档被排除，取 ≤720 的最高档")
        XCTAssertEqual(XinpianchangResolver.pickMP4(data, quality: .best)?.mp4,
                       "https://cdn/u720.mp4", "最高画质也只选有直链的最高档")
        XCTAssertEqual(XinpianchangResolver.pickMP4(data, quality: .p1080)?.title, "测试标题")
        XCTAssertEqual(XinpianchangResolver.pickMP4(data, quality: .best)?.userAgent, XinpianchangResolver.ua)
        XCTAssertNil(XinpianchangResolver.pickMP4(Data("{}".utf8), quality: .best), "结构不符 nil")

        let probed = try XCTUnwrap(XinpianchangResolver.parseProbeResult(data))
        XCTAssertEqual(probed.formats.map(\.id), ["102", "103"], "空 url 档位应被过滤")
        XCTAssertEqual(probed.formats.first?.fps, 25.0)
        XCTAssertEqual(XinpianchangResolver.pickMP4(data, quality: .best, selectedFormat: probed.formats[1])?.mp4,
                       "https://cdn/u360.mp4", "指定格式时应精确命中对应直链")
    }

    // MARK: - 微信视频号短链

    func testWechatShortID() {
        XCTAssertEqual(WechatChannelsResolver.shortID(from: "https://weixin.qq.com/sph/AgJUW8v3HU"),
                       "AgJUW8v3HU")
        XCTAssertEqual(WechatChannelsResolver.shortID(from: "https://channels.weixin.qq.com/finder-preview/pages/sph?id=AgJUW8v3HU"),
                       "AgJUW8v3HU", "?id= 形式")
        XCTAssertNil(WechatChannelsResolver.shortID(from: "https://example.com/sph/x"), "非微信域名 nil")
    }

    // MARK: - Pinterest → Vimeo 判定

    func testPinterestVimeoIDExtraction() {
        XCTAssertEqual(PinterestResolver.vimeoVideoID(in: #"src="https://vimeo.com/video/987654321""#),
                       "987654321", "/video/{id} 形式")
        XCTAssertEqual(PinterestResolver.vimeoVideoID(in: "href=https://vimeo.com/98765432"),
                       "98765432", "裸 {id} 形式")
        XCTAssertNil(PinterestResolver.vimeoVideoID(in: "visit https://vimeo.com for more"),
                     "纯首页不是视频 pin")
    }
}
