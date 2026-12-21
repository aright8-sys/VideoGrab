import XCTest

@testable import VideoGrab

final class MediaTests: XCTestCase {
    func testASSAndOptions() throws {
        let data = Data(#"<i><d p="1.23,1,25,16711680">Hi{\b1}</d><d p="2,5,25,255">顶</d></i>"#.utf8)
        let ass = try BulletScreen().ass(data)
        XCTAssertTrue(ass.contains("0:00:01.23"))
        XCTAssertTrue(ass.contains("\\move("))
        XCTAssertTrue(ass.contains("\\pos(960,"))
        XCTAssertTrue(ass.contains("0000FF"))
        XCTAssertFalse(ass.contains(#"{\b1}"#))
        var m = MediaOptions()
        XCTAssertTrue(m.arguments.isEmpty)
        m.subtitles = .embed
        m.cover = .sidecar
        XCTAssertTrue(m.arguments.contains("--embed-subs"))
        XCTAssertTrue(m.arguments.contains("--write-thumbnail"))
        m.clip = true
        m.start = 70
        XCTAssertFalse(m.valid)
    }
    @MainActor func testHDR() {
        XCTAssertTrue(MediaExport.isHDR("bt2020nc/bt2020/smpte2084"))
        XCTAssertFalse(MediaExport.isHDR("yuv420p bt709"))
    }
    @MainActor func testLocalExport() async throws {
        guard let source = ProcessInfo.processInfo.environment["VG_TEST_MOVIE"],
            let tool = ProcessInfo.processInfo.environment["VG_TEST_FFMPEG"]
        else { throw XCTSkip("Run scripts/test-media.sh for FFmpeg integration") }
        let file = URL(fileURLWithPath: source)
        var job = PendingJob(
            link: "https://example.org/video", quality: .best, codec: .quality,
            directory: file.deletingLastPathComponent())
        job.media.clip = true
        job.media.start = 0.5
        job.media.end = 2.5
        job.media.precise = true
        let out = try await MediaExport().export(file: file, job: job, tool: tool, notice: { _ in })
        XCTAssertTrue(FileManager.default.fileExists(atPath: job.directory.appendingPathComponent(out).path))
        let data = Data(#"<i><d p="0.1,5,25,16711680">VideoGrab</d></i>"#.utf8)
        try BulletScreen().ass(data).write(
            to: job.directory.appendingPathComponent("test.ass"), atomically: true, encoding: .utf8)
    }
}
