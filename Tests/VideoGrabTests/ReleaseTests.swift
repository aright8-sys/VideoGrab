import XCTest

@testable import VideoGrab

final class ReleaseTests: XCTestCase {
    @MainActor func testMembershipRequiresActiveStatus() {
        XCTAssertEqual(LoginManager.membership(["vipType": 1, "vipStatus": 0, "vipDueDate": 1000.0]), "大会员已过期")
        XCTAssertEqual(LoginManager.membership(["vipType": 0, "vipStatus": 0]), "普通用户")
        XCTAssertEqual(LoginManager.membership(["vip": ["status": 1, "type": 2]]), "年度大会员")
        XCTAssertEqual(LoginManager.membership(["vipType": 2]), "会员状态未知")
    }

    @MainActor func testResumeFromEmptyOrMatchingInput() {
        let first = PendingJob(
            link: "https://example.org/one.mp4", quality: .best, codec: .quality,
            directory: URL(fileURLWithPath: "/tmp"))
        var second = PendingJob(
            link: "https://example.org/two.mp4", quality: .best, codec: .quality, directory: first.directory)
        let queue = [first, second]
        XCTAssertEqual(AppState.resumeTargets("", in: queue), queue)
        XCTAssertEqual(AppState.resumeTargets(second.link, in: queue), [second])
        XCTAssertTrue(AppState.resumeTargets(first.link + "\nhttps://example.org/new.mp4", in: queue).isEmpty)
        second.failed = true
        XCTAssertEqual(AppState.resumeTargets("", in: [first, second]), [first])
    }

    func testSiteRefusalDoesNotOfferUnrelatedCoreUpdate() {
        let error = DownloadErrorClassifier.classify("解析新片场失败：媒体服务返回 HTTP 403")
        XCTAssertEqual(error.primaryAction, .retry)
        XCTAssertEqual(error.category, .rateLimited)
    }

    func testInterruptedHTTPS() {
        XCTAssertTrue(Downloader.canRetryTransfer("Got error: [SSL: UNEXPECTED_EOF_WHILE_READING]"))
        XCTAssertFalse(Downloader.canRetryTransfer("Login required"))
        let args = Downloader.httpsFallback("bv*[height<=720]+ba/b[height<=720]")
        XCTAssertTrue(args.hasPrefix("b[height<=720][protocol=https]/"))
        XCTAssertFalse(args.contains("1080"))
    }

    func testClipBoundaries() throws {
        let srt = """
            1
            00:00:02,000 --> 00:00:08,000
            BLUE

            2
            00:00:08,000 --> 00:00:14,000
            RED

            3
            00:00:14,000 --> 00:00:20,000
            GREEN
            """
        let cut = ClipCaptions.srt(srt.replacingOccurrences(of: "\n", with: "\r\n"), start: 3.5, end: 17.5)
        XCTAssertTrue(cut.contains("00:00:00,000 --> 00:00:04,500\nBLUE"))
        XCTAssertTrue(cut.contains("00:00:04,500 --> 00:00:10,500\nRED"))
        XCTAssertTrue(cut.contains("00:00:10,500 --> 00:00:14,000\nGREEN"))
        XCTAssertEqual(ClipCaptions.srt(srt, start: 20, end: 24), "")
        let xml = Data(#"<i><d p="2,1,25,256">Blue</d><d p="8,5,25,255">Red</d></i>"#.utf8)
        let ass = try BulletScreen().ass(xml, clip: 3.5..<9)
        XCTAssertTrue(ass.contains("Dialogue: 0,0:00:00.00,"))
        XCTAssertTrue(ass.contains("Dialogue: 0,0:00:04.50,0:00:05.50,"))
        XCTAssertTrue(ass.contains(#"\move(1563,"#))
    }

    func testRealPackageReplacement() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["VG_RELEASE"], let old = env["VG_PREVIOUS"] else {
            throw XCTSkip("Supply VG_RELEASE and VG_PREVIOUS to verify two local builds.")
        }
        let release = URL(fileURLWithPath: path)
        let previous = URL(fileURLWithPath: old)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let installed = root.appendingPathComponent("VideoGrab.app")
        let backup = root.appendingPathComponent("VideoGrab.old.app")
        try fm.copyItem(at: previous, to: installed)
        let bundle = try XCTUnwrap(Bundle(url: installed))
        let id = try XCTUnwrap(bundle.bundleIdentifier)
        let version = try XCTUnwrap(bundle.infoDictionary?["CFBundleShortVersionString"] as? String)
        let manifest = try JSONDecoder().decode(
            UpdateChecker.Manifest.self,
            from: Data(contentsOf: release.appendingPathComponent("manifest.json")))
        XCTAssertTrue(manifest.isValid)
        let zip = release.appendingPathComponent(manifest.asset)
        let damaged = root.appendingPathComponent("modified.zip")
        try fm.copyItem(at: zip, to: damaged)
        let writer = try FileHandle(forWritingTo: damaged)
        try writer.seekToEnd()
        try writer.write(contentsOf: Data([1]))
        try writer.close()
        func checked(_ file: URL) throws -> URL {
            try SelfUpdater.shared.validatedApp(
                zip: file, staging: root, wantHash: manifest.sha256,
                wantVersion: manifest.version, bundleID: id, currentVersion: version)
        }
        XCTAssertThrowsError(try checked(damaged)) { err in
            XCTAssertTrue(err.localizedDescription.contains("校验和"))
        }
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("payload").path))
        let binary = "Contents/MacOS/VideoGrab"
        let prior = try SelfUpdater.sha256Hex(of: installed.appendingPathComponent(binary))
        let validated = try checked(zip)
        let expected = try SelfUpdater.sha256Hex(of: validated.appendingPathComponent(binary))
        XCTAssertThrowsError(
            try SelfUpdater.replace(
                current: installed,
                newApp: root.appendingPathComponent("missing"), backup: backup))
        XCTAssertEqual(try SelfUpdater.sha256Hex(of: installed.appendingPathComponent(binary)), prior)
        try SelfUpdater.replace(current: installed, newApp: validated, backup: backup)
        XCTAssertEqual(try SelfUpdater.sha256Hex(of: installed.appendingPathComponent(binary)), expected)
        XCTAssertEqual(try SelfUpdater.sha256Hex(of: backup.appendingPathComponent(binary)), prior)
    }
}
