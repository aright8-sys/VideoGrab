import CryptoKit
import Foundation

/// Deno 运行时按需下载与版本锁定管理（用于 yt-dlp 解 YouTube JS / nsig 挑战）。
enum DenoRuntimeManager {
    struct AssetSpec: Equatable, Sendable {
        let version: String
        let url: URL
        let sha256: String
    }

    enum RuntimeError: LocalizedError {
        case downloadFailed(String)
        case checksumMismatch(expected: String, actual: String)
        case extractFailed(String)

        var errorDescription: String? {
            switch self {
            case .downloadFailed(let msg):
                return "下载 Deno 运行时失败：\(msg)"
            case .checksumMismatch(let expected, let actual):
                return "Deno 安装包校验失败（期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…），已中止安装。"
            case .extractFailed(let msg):
                return "解压 Deno 失败：\(msg)"
            }
        }
    }

    static let pinnedVersion = "v2.9.9"

    static func assetForCurrentArch(isArm64: Bool = {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }()) -> AssetSpec {
        if isArm64 {
            return AssetSpec(
                version: pinnedVersion,
                url: URL(string: "https://github.com/denoland/deno/releases/download/v2.9.9/deno-aarch64-apple-darwin.zip")!,
                sha256: "09a92f9c78ae8f6215631156dd5585f038aa81f9e20d185d6f8a7dcfe925e17f"
            )
        }
        return AssetSpec(
            version: pinnedVersion,
            url: URL(string: "https://github.com/denoland/deno/releases/download/v2.9.9/deno-x86_64-apple-darwin.zip")!,
            sha256: "a9b39ef1fb1839eb3a5c37573f3967ce43be4ea0cc0592cacec7a924b2f9e6cb"
        )
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func verifyArchive(_ data: Data, expectedSHA256: String) -> Bool {
        sha256Hex(of: data).lowercased() == expectedSHA256.lowercased()
    }

    static func locateExistingDeno(appSupportBin: URL) -> String? {
        let candidates = [
            appSupportBin.appendingPathComponent("deno").path,
            "/opt/homebrew/bin/deno",
            "/usr/local/bin/deno",
            NSHomeDirectory() + "/.deno/bin/deno",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// 返回可用的 deno 可执行路径；若本机没有，则按锁定版本 + SHA-256 从 GitHub 下载并解压到 `appSupportBin/deno`。
    static func ensureInstalled(appSupportBin: URL, proxyURL: String?) async throws -> String {
        if let existing = locateExistingDeno(appSupportBin: appSupportBin) {
            return existing
        }

        let spec = assetForCurrentArch()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 180
        if let proxyDict = Sniffer.proxyDictionary(from: proxyURL) {
            cfg.connectionProxyDictionary = proxyDict
        }
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        let (data, resp): (Data, URLResponse)
        do {
            (data, resp) = try await session.data(from: spec.url)
        } catch {
            throw RuntimeError.downloadFailed(error.localizedDescription)
        }

        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            throw RuntimeError.downloadFailed("HTTP \(http.statusCode)")
        }

        let actualHash = sha256Hex(of: data)
        guard actualHash.lowercased() == spec.sha256.lowercased() else {
            throw RuntimeError.checksumMismatch(expected: spec.sha256, actual: actualHash)
        }

        let fm = FileManager.default
        try fm.createDirectory(at: appSupportBin, withIntermediateDirectories: true)

        let tempDir = fm.temporaryDirectory.appendingPathComponent("VideoGrab-Deno-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let zipURL = tempDir.appendingPathComponent("deno.zip")
        try data.write(to: zipURL)

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-o", zipURL.path, "-d", tempDir.path]
        let pipe = Pipe()
        unzip.standardOutput = pipe
        unzip.standardError = pipe
        do {
            try unzip.run()
            unzip.waitUntilExit()
        } catch {
            throw RuntimeError.extractFailed(error.localizedDescription)
        }

        guard unzip.terminationStatus == 0 else {
            let err = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw RuntimeError.extractFailed("退出码 \(unzip.terminationStatus) \(err)")
        }

        let extracted = tempDir.appendingPathComponent("deno")
        guard fm.fileExists(atPath: extracted.path) else {
            throw RuntimeError.extractFailed("压缩包中未找到 deno 可执行文件")
        }

        let dest = appSupportBin.appendingPathComponent("deno")
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: extracted, to: dest)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)

        let xattr = Process()
        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattr.arguments = ["-dr", "com.apple.quarantine", dest.path]
        xattr.standardOutput = FileHandle.nullDevice
        xattr.standardError = FileHandle.nullDevice
        try? xattr.run()
        xattr.waitUntilExit()

        return dest.path
    }
}
