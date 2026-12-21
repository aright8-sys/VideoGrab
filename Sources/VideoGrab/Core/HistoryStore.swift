import CryptoKit
import Foundation
import SQLite3

struct HistoryStore {
    var key: SymmetricKey?
    var root = VGPaths.root
    private func execute<T>(_ query: String, _ action: (OpaquePointer) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var db: OpaquePointer?
        let path = root.appendingPathComponent("history.sqlite").path
        defer { sqlite3_close(db) }
        guard sqlite3_open(path, &db) == SQLITE_OK,
            sqlite3_exec(
                db,
                "CREATE TABLE IF NOT EXISTS history(id TEXT PRIMARY KEY, date REAL NOT NULL, payload BLOB NOT NULL)",
                nil, nil, nil) == SQLITE_OK
        else { throw MediaError("无法打开历史记录") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw MediaError("历史记录格式错误")
        }
        defer { sqlite3_finalize(stmt) }
        return try action(stmt)
    }
    func insert(_ item: RecentDownload) throws {
        let id = item.id.uuidString
        let data = try Vault.seal(JSONEncoder().encode(item), context: id, key: key)
        try execute("INSERT OR REPLACE INTO history VALUES (?,?,?)") { stmt in
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, id, -1, transient)
            sqlite3_bind_double(stmt, 2, item.date.timeIntervalSince1970)
            _ = data.withUnsafeBytes { sqlite3_bind_blob(stmt, 3, $0.baseAddress, Int32(data.count), transient) }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw MediaError("无法保存历史记录") }
        }
    }
    func load() throws -> [RecentDownload] {
        try execute("SELECT id,payload FROM history ORDER BY date DESC") { stmt in
            var results = [RecentDownload]()
            var cached = key
            while true {
                let result = sqlite3_step(stmt)
                if result == SQLITE_DONE { return results }
                guard result == SQLITE_ROW, let id = sqlite3_column_text(stmt, 0),
                    let bytes = sqlite3_column_blob(stmt, 1)
                else { throw MediaError("读取历史记录失败") }
                if cached == nil { cached = try Vault.key() }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1)))
                let clear = try Vault.open(data, context: String(cString: id), key: cached)
                results.append(try JSONDecoder().decode(RecentDownload.self, from: clear))
            }
        }
    }
    func remove(_ id: UUID) throws {
        try execute("DELETE FROM history WHERE id=?") { stmt in
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw MediaError("无法移除历史记录") }
        }
    }
}

extension RecentDownload {
    var platform: String {
        if url.hasPrefix("/") || url.hasPrefix("magnet:") { return "BT" }
        let host = URL(string: url)?.host ?? ""
        if let site = LoginSite.site(for: host) { return site.title }
        if Sites.isXinpianchang(host) { return "新片场" }
        if Sites.isPinterest(host) { return "Pinterest" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    var local: URL { saveDir.appendingPathComponent(name) }
}

enum ActivityLog {
    static let directory = VGPaths.root.appendingPathComponent("logs", isDirectory: true)
    static var today: URL {
        directory.appendingPathComponent(String(Date().ISO8601Format().prefix(10)) + ".log")
    }
    static func append(_ event: String) {
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = today
            if !fm.fileExists(atPath: file.path) {
                fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
                let old = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "log" && $0.lastPathComponent.count == 14 }
                    .sorted { $0.lastPathComponent > $1.lastPathComponent }.dropFirst(7)
                for url in old { try? fm.removeItem(at: url) }
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("\(Date().ISO8601Format()) \(Privacy.clean(event))\n".utf8))
        } catch { return }
    }
    static var report: String {
        let content = (try? String(contentsOf: today, encoding: .utf8)) ?? "今天还没有下载记录"
        return "VideoGrab \(UpdateChecker.currentVersion)\n" + Privacy.clean(String(content.suffix(32000)))
    }
}
