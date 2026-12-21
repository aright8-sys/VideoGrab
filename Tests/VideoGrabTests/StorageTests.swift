import CryptoKit
import XCTest

@testable import VideoGrab

final class StorageTests: XCTestCase {
    func testEncryptedQueue() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TaskStore(key: SymmetricKey(size: .bits256), root: dir)
        let job = PendingJob(
            link: "https://example.org/a?token=confidential", quality: .p720, codec: .compact, directory: dir)
        try store.save([job])
        XCTAssertEqual(try store.load(), [job])
        XCTAssertFalse(try String(contentsOf: store.file, encoding: .utf8).contains("confidential"))
        var bad = store
        bad.key = SymmetricKey(size: .bits256)
        XCTAssertThrowsError(try bad.load())
        try store.save([])
        XCTAssertTrue(try store.load().isEmpty)
    }
    func testCookieScopesAndPrivacy() throws {
        let input =
            "#HttpOnly_.bilibili.com\tTRUE\t/\tTRUE\t0\tSESSDATA\tvalid\n.evil.com\tTRUE\t/\tTRUE\t0\tsecret\tno\n.bilibili.com\tTRUE\t/\tTRUE\t100\told\tbad"
        let record = LoginRecord(text: try LoginRecord.parse(input, site: .bili))
        XCTAssertEqual(record.cookies.map(\.value), ["valid"])
        XCTAssertThrowsError(try LoginRecord.parse(input, site: .youtube))
        let file = try record.descriptor()
        XCTAssertEqual(try file.readToEnd(), Data(record.text.utf8))
        XCTAssertFalse(
            Privacy.clean("https://sample?t=private\nCookie: SESSDATA=private\naccess_token=private").contains(
                "private"))
    }
    func testPlayerOnlyRacesSameResource() {
        let page =
            #"["https://a.bilivideo.com/t.m4s?x=1","https://evil.com/t.m4s","https://a.bilivideo.com/y.m4s"]"#
        XCTAssertEqual(
            StreamPlan.mirrors(of: URL(string: "https://p.bilivideo.com/t.m4s")!, page: page),
            ["https://a.bilivideo.com/t.m4s?x=1"])
    }
}
