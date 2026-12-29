import CryptoKit
import Foundation
import Security

enum VaultError: LocalizedError {
    case locked, invalid, expired
    var errorDescription: String? {
        switch self {
        case .locked: return "无法访问本机钥匙串，请解锁后重试。"
        case .invalid: return "没有找到该站点的有效登录信息。"
        case .expired: return "登录已过期，请重新扫码。"
        }
    }
}

enum Vault {
    // The OS may require approval after a locally signed application update.
    // Reuse the authorized key only inside this process, never in UserDefaults.
    private static let lock = NSLock()
    private static var sessionKey: SymmetricKey?
    private static var authorizing = false

    static func key() throws -> SymmetricKey {
        // If authorization is already pending, callers on the UI thread must not wait on it.
        let cached: SymmetricKey? = try lock.withLock {
            if let sessionKey { return sessionKey }
            guard !authorizing else { throw VaultError.locked }
            authorizing = true
            return nil
        }
        if let cached { return cached }
        defer { lock.withLock { authorizing = false } }
        let key = try readOrCreateKey()
        lock.withLock { sessionKey = key }
        return key
    }

    private static func readOrCreateKey(retry: Bool = true) throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.local.VideoGrab.vault", kSecAttrAccount as String: "local.v1",
        ]
        var result: CFTypeRef?
        var lookup = query
        lookup[kSecReturnData as String] = true
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 { return SymmetricKey(data: data) }
        guard status == errSecItemNotFound else { throw VaultError.locked }
        let key = SymmetricKey(size: .bits256)
        var add = query
        add[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let created = SecItemAdd(add as CFDictionary, nil)
        if created == errSecDuplicateItem && retry { return try readOrCreateKey(retry: false) }
        guard created == errSecSuccess else { throw VaultError.locked }
        return key
    }
    static func seal(_ value: Data, context: String, key: SymmetricKey? = nil) throws -> Data {
        try AES.GCM.seal(value, using: key ?? self.key(), authenticating: Data(context.utf8)).combined!
    }
    static func open(_ data: Data, context: String, key: SymmetricKey? = nil) throws -> Data {
        try AES.GCM.open(
            AES.GCM.SealedBox(combined: data), using: key ?? self.key(), authenticating: Data(context.utf8))
    }
}

enum LoginSite: String, CaseIterable, Identifiable, Codable {
    case bili = "bilibili.com"
    case red = "xiaohongshu.com"
    case instagram = "instagram.com"
    case x = "x.com"
    case youtube = "youtube.com"
    case douyin = "douyin.com"
    case kuaishou = "kuaishou.com"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bili: return "哔哩哔哩"
        case .red: return "小红书"
        case .instagram: return "Instagram"
        case .x: return "X"
        case .youtube: return "YouTube"
        case .douyin: return "抖音"
        case .kuaishou: return "快手"
        }
    }
    var cookieDomains: [String] {
        switch self {
        case .youtube: return ["youtube.com", "google.com"]
        case .x: return ["x.com", "twitter.com"]
        default: return [rawValue]
        }
    }
    var page: URL { URL(string: "https://" + (self == .x ? "" : "www.") + rawValue + "/")! }
    static func site(for host: String) -> Self? {
        if Sites.isBilibili(host) { return .bili }
        if Sites.isXiaohongshu(host) { return .red }
        if Sites.isYouTube(host) { return .youtube }
        if Sites.isInstagram(host) { return .instagram }
        if Sites.matches(host, ["x.com", "twitter.com"]) { return .x }
        return allCases.first { Sites.matches(host, [$0.rawValue]) }
    }
    var file: URL { VGPaths.root.appendingPathComponent("cookies/\(rawValue).enc") }
    var stored: Bool { FileManager.default.fileExists(atPath: file.path) }
    func read() throws -> LoginRecord? {
        guard stored else { return nil }
        return try JSONDecoder().decode(
            LoginRecord.self, from: Vault.open(Data(contentsOf: file), context: rawValue))
    }
    func save(_ record: LoginRecord) throws {
        let data = try Vault.seal(JSONEncoder().encode(record), context: rawValue)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    func clear() throws { if stored { try FileManager.default.removeItem(at: file) } }
}

struct LoginRecord: Codable {
    var text: String
    var refresh: String?
    var access: String?
    var expires: Date?
    var client: TVClient?
    var refreshed = Date()

    static func parse(_ input: String, site: LoginSite) throws -> String {
        let rows = input.components(separatedBy: .newlines).compactMap { line -> String? in
            var row = line
            if row.hasPrefix("#HttpOnly_") { row.removeFirst(10) }
            guard !row.hasPrefix("#") else { return nil }
            let f = row.components(separatedBy: "\t")
            guard f.count == 7, f[2].hasPrefix("/"), !f[5].isEmpty,
                ["TRUE", "FALSE"].contains(f[1]), ["TRUE", "FALSE"].contains(f[3]),
                let exp = Double(f[4]), exp == 0 || exp > Date().timeIntervalSince1970,
                Sites.matches(f[0].trimmingCharacters(in: CharacterSet(charactersIn: ".")), site.cookieDomains)
            else { return nil }
            return row
        }
        guard !rows.isEmpty else { throw VaultError.invalid }
        return "# Netscape HTTP Cookie File\n" + rows.joined(separator: "\n") + "\n"
    }
    static func export(_ cookies: [HTTPCookie], site: LoginSite) throws -> String {
        let rows = cookies.map { c in
            [
                c.domain, c.domain.hasPrefix(".") ? "TRUE" : "FALSE", c.path,
                c.isSecure ? "TRUE" : "FALSE", String(Int(c.expiresDate?.timeIntervalSince1970 ?? 0)),
                c.name, c.value,
            ].joined(separator: "\t")
        }
        return try parse(rows.joined(separator: "\n"), site: site)
    }
    var cookies: [HTTPCookie] {
        text.components(separatedBy: .newlines).compactMap { row in
            let f = row.components(separatedBy: "\t")
            guard f.count == 7, let exp = Double(f[4]), exp == 0 || exp > Date().timeIntervalSince1970 else {
                return nil
            }
            var p: [HTTPCookiePropertyKey: Any] = [.domain: f[0], .path: f[2], .name: f[5], .value: f[6]]
            if f[3] == "TRUE" { p[.secure] = "TRUE" }
            if exp > 0 { p[.expires] = Date(timeIntervalSince1970: exp) }
            return HTTPCookie(properties: p)
        }
    }

    // Give yt-dlp a seekable Netscape file via stdin. Unlink before writing
    // anything, including when yt-dlp writes its updated cookie jar on exit.
    func descriptor() throws -> FileHandle {
        let name = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        let fd = Darwin.open(name, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw VaultError.locked }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard unlink(name) == 0 else { throw VaultError.locked }
        try handle.write(contentsOf: Data(text.utf8))
        try handle.seek(toOffset: 0)
        return handle
    }
}

enum Privacy {
    static func clean(_ line: String) -> String {
        line.replacingOccurrences(
            of:
                #"(?i)(?:cookie|authorization|bearer|sessdata|csrf|bili_jct|access[_-]?(?:token|key)|refresh_token|password|auth_code|signature|token|qrcode_key)\b[\s:=]+[^\r\n]+"#,
            with: "[已隐藏]", options: .regularExpression
        )
        .replacingOccurrences(of: #"(?i)(?:https?|magnet|thunder):\S+"#, with: "[链接]", options: .regularExpression)
        .replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}
