import CryptoKit
import Foundation

enum VGPaths {
    static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("VideoGrab", isDirectory: true)
}

struct PendingJob: Identifiable, Codable, Equatable {
    var id = UUID()
    var link: String
    var quality: Quality
    var codec: CodecPreference
    var directory: URL
    var format: MediaFormat?
    var media = MediaOptions()
    var freshCopy: Bool?
    var gallery: [GalleryImage]?
    var galleryTitle: String?
    var torrentFiles: [Int]?
    var torrentTitle: String?
    var torrentHash: String?
    var failed = false
    var label: String {
        if let torrentTitle { return torrentTitle }
        guard let url = URL(string: link), let host = url.host else { return "下载任务" }
        return host + "  " + url.lastPathComponent
    }
}

struct TaskStore {
    var key: SymmetricKey?
    var root = VGPaths.root
    var file: URL { root.appendingPathComponent("tasks.json") }
    func save(_ jobs: [PendingJob]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if jobs.isEmpty {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return
        }
        let encrypted = try Vault.seal(JSONEncoder().encode(jobs), context: "queue.v1", key: key)
        try JSONEncoder().encode(encrypted).write(to: file, options: .atomic)
    }
    func load() throws -> [PendingJob] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let encrypted = try JSONDecoder().decode(Data.self, from: Data(contentsOf: file))
        return try JSONDecoder().decode(
            [PendingJob].self, from: Vault.open(encrypted, context: "queue.v1", key: key))
    }
}
