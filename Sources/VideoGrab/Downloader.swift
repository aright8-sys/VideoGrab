import Foundation
import Darwin
import SQLite3

enum Quality: String, Codable, CaseIterable, Identifiable, Sendable {
    case best = "最高画质"
    case p1080 = "1080p"
    case p720 = "720p"
    case audio = "仅音频 (MP3)"

    var id: String { rawValue }

    // 画质选择器上显示的简短标签
    var shortLabel: String {
        switch self {
        case .best:  return "最高"
        case .p1080: return "1080p"
        case .p720:  return "720p"
        case .audio: return "音频"
        }
    }

    // 画质选择器上的图标
    var icon: String {
        switch self {
        case .best:  return "sparkles"
        case .p1080: return "4k.tv"
        case .p720:  return "tv"
        case .audio: return "music.note"
        }
    }

    // 传给 yt-dlp 的格式/输出参数
    var formatArgs: [String] {
        switch self {
        case .best:
            return ["-f", "bv*+ba/b", "--merge-output-format", "mp4"]
        case .p1080:
            return ["-f", "bv*[height<=1080]+ba/b[height<=1080]", "--merge-output-format", "mp4"]
        case .p720:
            return ["-f", "bv*[height<=720]+ba/b[height<=720]", "--merge-output-format", "mp4"]
        case .audio:
            return ["-x", "--audio-format", "mp3", "--audio-quality", "0"]
        }
    }
}

enum DownloadResult {
    case success(String)   // 文件名
    case failure(String)   // 错误信息
}

@MainActor
final class Downloader {
    let engine = EngineClient()
    var media = MediaOptions()
    var copyTag: String?
    var mediaTool: String? { ffmpegDir().map { $0 + "/ffmpeg" } }
    private var process: Process?
    private var directDownloader: DirectDownloader?
    private let appSupportBin: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("VideoGrab/bin", isDirectory: true)
    }()

    var managedBinDir: URL { appSupportBin }

    // MARK: - 二进制路径解析

    // 优先用 App Support 里可自更新的内核，其次用 .app 内打包的，最后回退到 brew 路径（仅开发用）
    private func ytDlpPath() -> String? {
        ensureBundledBinaries()
        var candidates: [String] = [appSupportBin.appendingPathComponent("yt-dlp").path]
        if let b = bundledBinDir()?.appendingPathComponent("yt-dlp").path { candidates.append(b) }
        candidates += ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func ffmpegDir() -> String? {
        ensureBundledBinaries()
        var candidates: [String] = [appSupportBin.path]
        if let b = bundledBinDir()?.path { candidates.append(b) }
        candidates += ["/opt/homebrew/bin", "/usr/local/bin"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0 + "/ffmpeg") }
    }

    private func bundledBinDir() -> URL? {
        Bundle.main.resourceURL?.appendingPathComponent("bin", isDirectory: true)
    }

    // MARK: - 代理路由（关键）
    //
    // 国内站点（B站/新片场）必须直连——走 Clash 代理会被截断连接；
    // 其他站点优先使用本地代理，没有可用代理时直连。
    // GUI App 不继承 shell 的 *_proxy 环境变量，所以这里自动探测本地代理端口。

    // 探测常见的本地代理端口（Clash/mihomo 默认 7897/7890 等）。
    // 端口通 ≠ 是代理：8080/8888 上任何一个本地开发服务器都会造成误判，
    // 导致国外站全走错路。所以对每个开放端口再发一次真实请求验证它能转发 HTTP。
    private nonisolated func detectLocalProxy(_ done: @escaping (String?) -> Void) {
        let candidates = [7897, 7890, 7891, 1087, 8080, 8888]
        func check(_ i: Int) {
            guard i < candidates.count else { done(nil); return }
            let port = candidates[i]
            guard Self.isPortOpen(port: port) else { check(i + 1); return }
            Self.verifyProxyPort(port: port) { ok in
                ok ? done("http://127.0.0.1:\(port)") : check(i + 1)
            }
        }
        check(0)
    }

    // 让候选端口代发一次真实请求：能带回 HTTP 响应即为可用代理；
    // 普通网站服务器处理不了代理式请求，必然报错，借此与真代理区分。
    // 注意：必须用 HTTPS。App 未配置 ATS 例外，URLSession 会被 ATS 拒绝明文
    // HTTP 请求（code -1022），导致代理探测永远失败——国外站全部报「需要本地代理」。
    private nonisolated static func verifyProxyPort(port: Int, done: @escaping (Bool) -> Void) {
        guard let url = URL(string: "https://www.gstatic.com/generate_204") else { done(false); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 4
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4
        cfg.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: port,
            kCFNetworkProxiesHTTPSEnable as String: 1,
            kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPSPort as String: port,
        ]
        let s = URLSession(configuration: cfg)
        s.dataTask(with: req) { _, resp, err in
            done(err == nil && (resp as? HTTPURLResponse)?.statusCode == 204)
            s.finishTasksAndInvalidate()
        }.resume()
    }

    private nonisolated static func isPortOpen(port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return r == 0   // 本地连接会立即成功或被拒绝，无需超时控制
    }

    // 按目标主机决定 --proxy 参数（异步：探测代理要发真实请求验证）
    private nonisolated func proxyArgs(forHost host: String, _ done: @escaping ([String]?) -> Void) {
        if let selected = ProxyChoice.override(for:host) { done(["--proxy",selected]); return }
        if Sites.isCNHost(host) { done(["--proxy", ""]); return }   // 国内站直连
        detectLocalProxy { p in
            done(["--proxy",p ?? ""])
        }
    }

    /// 解析当前主机应使用的代理地址（国内站或无法探测时返回 nil）。
    func resolveProxyURL(forHost host: String) async -> String? {
        if let selected = ProxyChoice.override(for:host) { return selected.isEmpty ? nil : selected }
        if Sites.isCNHost(host) { return nil }
        return await withCheckedContinuation { continuation in
            detectLocalProxy { proxy in
                continuation.resume(returning: proxy)
            }
        }
    }

    // 去掉继承来的代理环境变量，让 --proxy 参数说了算（行为与启动方式无关）
    private func cleanedEnv() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for k in ["http_proxy", "https_proxy", "all_proxy", "ftp_proxy", "no_proxy",
                  "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "FTP_PROXY", "NO_PROXY",
                  "CLASH_PROXY"] {
            env[k] = nil
        }
        // yt-dlp 解 YouTube nsig 挑战需要 JS 运行时(deno)；Finder 启动的 GUI 不继承 homebrew PATH，手动补上，否则 YouTube 报「This video is not available」
        var paths: [String] = [appSupportBin.path]
        if let ff = ffmpegDir(), ff != appSupportBin.path { paths.append(ff) }
        paths += ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.deno/bin"]
        paths.append(env["PATH"] ?? "/usr/bin:/bin")
        env["PATH"] = paths.joined(separator: ":")
        return env
    }

    enum ChromeAccessState: Equatable, Sendable {
        case readable(spec: String)
        case permissionDenied
        case notInstalled
    }

    nonisolated static func chromeAccessState(
        forHost host: String,
        chromeRoot: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true)
    ) -> ChromeAccessState {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: chromeRoot.path, isDirectory: &isDir), isDir.boolValue else {
            return .notInstalled
        }
        let entries: [URL]
        do {
            entries = try fm.contentsOfDirectory(
                at: chromeRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            return .permissionDenied
        }
        var candidates: [(name: String, cookiesURL: URL, modified: Date)] = []
        for entry in entries {
            let name = entry.lastPathComponent
            guard name == "Default" || name.hasPrefix("Profile ") else { continue }
            var subDir: ObjCBool = false
            guard fm.fileExists(atPath: entry.path, isDirectory: &subDir), subDir.boolValue else { continue }
            let cookiesURL = entry.appendingPathComponent("Cookies")
            guard fm.fileExists(atPath: cookiesURL.path) else { continue }
            let attrs = try? fm.attributesOfItem(atPath: cookiesURL.path)
            let modified = (attrs?[.modificationDate] as? Date) ?? .distantPast
            candidates.append((name: name, cookiesURL: cookiesURL, modified: modified))
        }
        guard candidates.count >= 2 else { return .readable(spec: "chrome") }
        candidates.sort { $0.modified > $1.modified }
        for candidate in candidates {
            if profileHasSiteCookies(cookiesFile: candidate.cookiesURL, forHost: host) {
                return .readable(spec: "chrome:\(candidate.name)")
            }
        }
        return .readable(spec: "chrome")
    }

    nonisolated static func chromeBrowserSpec(
        forHost host: String,
        chromeRoot: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true)
    ) -> String {
        switch chromeAccessState(forHost: host, chromeRoot: chromeRoot) {
        case .readable(let spec): return spec
        case .permissionDenied, .notInstalled: return "chrome"
        }
    }

    private nonisolated static func profileHasSiteCookies(cookiesFile: URL, forHost host: String) -> Bool {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("vg-chrome-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            return false
        }
        defer { try? fm.removeItem(at: tempDir) }

        let copyURL = tempDir.appendingPathComponent("Cookies")
        do {
            try fm.copyItem(at: cookiesFile, to: copyURL)
        } catch {
            return false
        }
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: cookiesFile.path + suffix)
            if fm.fileExists(atPath: sidecar.path) {
                try? fm.copyItem(at: sidecar, to: URL(fileURLWithPath: copyURL.path + suffix))
            }
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(copyURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            return false
        }
        defer { sqlite3_close(db) }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT host_key, name, expires_utc FROM cookies", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }

        let nowChromeUTC = Int64((Date().timeIntervalSince1970 + 11_644_473_600) * 1_000_000)
        let isYouTube = Sites.isYouTube(host)
        let isBilibili = Sites.isBilibili(host)
        let fallbackDomains = LoginSite.site(for: host)?.cookieDomains ?? [host.lowercased()]
        var youtubeNames = Set<String>()

        while sqlite3_step(stmt) == SQLITE_ROW {
            let expiresUTC = sqlite3_column_int64(stmt, 2)
            if expiresUTC != 0 && expiresUTC <= nowChromeUTC { continue }
            guard let hostPtr = sqlite3_column_text(stmt, 0),
                  let namePtr = sqlite3_column_text(stmt, 1) else { continue }
            let cleanHost = String(cString: hostPtr).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let name = String(cString: namePtr)
            if isYouTube {
                if Sites.matches(cleanHost, ["youtube.com"]) {
                    youtubeNames.insert(name)
                }
            } else if isBilibili {
                if Sites.matches(cleanHost, ["bilibili.com"]) && name == "SESSDATA" {
                    return true
                }
            } else if Sites.matches(cleanHost, fallbackDomains) {
                return true
            }
        }
        if isYouTube {
            return youtubeNames.contains("LOGIN_INFO")
                && !youtubeNames.isDisjoint(with: ["SAPISID", "__Secure-1PAPISID", "__Secure-3PAPISID"])
        }
        return false
    }

    private func credentials(host: String, forceBrowserCookies: Bool = false) throws -> (args:[String], record:LoginRecord?, chromeBlocked:Bool) {
        if let record = try LoginSite.site(for:host)?.read() {
            return (["--cookies","/dev/fd/0"],record,false)
        }
        if UserDefaults.standard.bool(forKey:"VideoGrab.chromeFallback") && (forceBrowserCookies || Sites.needsCookies(host)) {
            switch Self.chromeAccessState(forHost: host) {
            case .readable(let spec):
                return (["--cookies-from-browser", spec], nil, false)
            case .permissionDenied:
                return ([], nil, true)
            case .notInstalled:
                return (["--cookies-from-browser", "chrome"], nil, false)
            }
        }
        return ([],nil,false)
    }

    // 首次运行把打包的 yt-dlp + ffmpeg 拷到 App Support（可写、可自更新）
    private func ensureBundledBinaries() {
        let fm = FileManager.default
        guard let bundledDir = bundledBinDir() else { return }
        try? fm.createDirectory(at: appSupportBin, withIntermediateDirectories: true)
        for name in ["yt-dlp", "ffmpeg"] {
            let src = bundledDir.appendingPathComponent(name)
            guard fm.isExecutableFile(atPath: src.path) else { continue }
            let dst = appSupportBin.appendingPathComponent(name)
            if fm.fileExists(atPath: dst.path) {
                if name == "yt-dlp" { continue } // yt-dlp 可自更新，绝不覆盖（升级走「更新内核」）
                // ffmpeg 没有自更新通道：不处理的话用户目录里永远停在首装版本。
                // App 升级后打包版本变了（大小不同作指纹）就覆盖。
                let srcSize = (try? fm.attributesOfItem(atPath: src.path)[.size]) as? Int
                let dstSize = (try? fm.attributesOfItem(atPath: dst.path)[.size]) as? Int
                if srcSize != nil, srcSize == dstSize { continue }
            }
            try? fm.removeItem(at: dst)
            try? fm.copyItem(at: src, to: dst)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dst.path)
        }
    }

    // MARK: - 下载

    func download(url: String, quality: Quality, saveDir: URL,
                  codecPreference: CodecPreference = .compatible,
                  selectedFormat: MediaFormat? = nil,
                  extraHeaders: [String: String] = [:],
                  onProgress: @escaping (Double?, String?) -> Void,
                  onFinish: @escaping (DownloadResult) -> Void) {
        guard let ytDlp = ytDlpPath() else {
            onFinish(.failure("找不到 yt-dlp，请重新构建 App。"))
            return
        }
        guard let ffmpeg = ffmpegDir() else {
            onFinish(.failure("找不到 ffmpeg，请重新构建 App。"))
            return
        }

        let normalized = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = URL(string: normalized)?.host ?? ""
        var args = MediaFormatParser.ytDlpFormatArgs(
            quality: quality,
            codecPreference: codecPreference,
            selectedFormat: selectedFormat
        )
        var auth: (args:[String], record:LoginRecord?, chromeBlocked:Bool)
        do { auth = try credentials(host:host) }
        catch { onFinish(.failure("无法读取登录信息，请前往设置重新登录。")); return }
        if let raw = extraHeaders["Cookie"], !host.isEmpty, auth.record == nil {
            let pairs = raw.split(separator:";").compactMap { item -> String? in
                let pair = item.trimmingCharacters(in:.whitespaces).split(separator:"=",maxSplits:1)
                guard pair.count == 2, !item.contains(where:{ $0.isNewline || $0 == "\t" }) else { return nil }
                return "\(host)\tFALSE\t/\tTRUE\t0\t\(pair[0])\t\(pair[1])"
            }
            if !pairs.isEmpty {
                auth = (["--cookies","/dev/fd/0"],LoginRecord(text:"# Netscape HTTP Cookie File\n"+pairs.joined(separator:"\n")+"\n"),false)
            }
        }
        args += ["--ignore-config"] + auth.args
        let fallbackHost: String? = (!host.isEmpty && auth.args.isEmpty && !auth.chromeBlocked && UserDefaults.standard.bool(forKey: "VideoGrab.chromeFallback")) ? host : nil
        for key in extraHeaders.keys.sorted() where key.lowercased() != "cookie" {
            if let value = extraHeaders[key], !value.isEmpty {
                args += ["--add-header", "\(key):\(value)"]
            }
        }
        var outputTpl = MediaFormatParser.outputTemplate(
            saveDir: saveDir,
            quality: quality,
            selectedFormat: selectedFormat
        )
        if let copyTag {
            outputTpl = outputTpl.replacingOccurrences(of:".%(ext)s",with:" [副本-\(copyTag)].%(ext)s")
        }
        if quality != .audio { args += media.arguments }
        args += ["--newline", "--no-playlist", "--continue", "-N", "8", "--abort-on-unavailable-fragments",
                 "--progress-delta", "0.2", "--no-simulate", "--progress", "--print", "after_move:VG_FILE:%(filepath)s",
                 "--socket-timeout", "30", "--retries", "5", "--fragment-retries", "5",
                 "-o", outputTpl,
                 "--ffmpeg-location", ffmpeg]

        if quality != .audio && selectedFormat?.isAudioOnly != true {
            args += ["--remux-video", "mp4"]
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ytDlp)
        proc.environment = cleanedEnv()
        do { if let record = auth.record { proc.standardInput = try record.descriptor() } }
        catch { onFinish(.failure("读取登录状态失败。")); return }
        process = proc

        proxyArgs(forHost: host) { [args, auth] proxy in
            Task { @MainActor in
                guard self.process === proc else { return }
                guard let proxy else {
                    self.process = nil
                    onFinish(.failure("YouTube 等国外站点需要本地代理（Clash 等）。请先启动代理，或确认端口为 7897/7890。"))
                    return
                }

                if Sites.isBilibili(host), quality != .audio, selectedFormat?.isAudioOnly != true,
                   EngineClient.binary != nil, self.copyTag == nil, self.media.arguments.isEmpty, proxy.last == "", let page = URL(string: normalized) {
                    let probe = Process()
                    probe.executableURL = proc.executableURL
                    probe.environment = proc.environment
                    probe.standardInput = try? auth.record?.descriptor()
                    probe.arguments = Array(args.prefix(while: { $0 != "--newline" })) + proxy + ["--no-playlist","--socket-timeout","20","--dump-single-json","--",normalized]
                    let raw = await self.readPlan(probe)
                    guard self.process === proc else { return }
                    let html = await StreamPlan.playerInfo(page:page,login:auth.record)
                    guard self.process === proc else { return }
                    if let plan = StreamPlan(info: raw, directory: saveDir, tag: selectedFormat?.id ?? quality.shortLabel, page: html) {
                        self.process = nil
                        self.startTracks(plan, in: saveDir, ffmpeg: ffmpeg + "/ffmpeg", onProgress: onProgress, onFinish: onFinish)
                        return
                    }
                }
                proc.arguments = args + proxy + ["--", normalized]
                self.runDownload(proc, retryOnForbidden: Sites.isYouTube(host), allowAlternateStream: selectedFormat == nil && quality != .audio,
                                 browserCookieFallbackHost: fallbackHost,
                                 chromeBlocked: auth.chromeBlocked,
                                 onProgress: onProgress, onFinish: onFinish)
            }
        }
    }

    private var planProbe: Process?
    private func readPlan(_ p: Process) async -> Data {
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return Data() }
        planProbe = p
        defer { if planProbe === p { planProbe = nil } }
        return await Task.detached {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return p.terminationStatus == 0 ? data : Data()
        }.value
    }

    nonisolated static func canRetryTransfer(_ text: String) -> Bool {
        ["HTTP Error 403", "UNEXPECTED_EOF_WHILE_READING", "Connection reset by peer",
         "Remote end closed connection", "timed out"].contains { text.contains($0) }
    }

    // Only automatic presets may reselect a stream. Keep the user's resolution cap.
    nonisolated static func httpsFallback(_ original: String) -> String {
        let cap = original.firstMatch(of: #/\[height<=\d+\]/#).map { String($0.0) } ?? ""
        return "b\(cap)[protocol=https]/bv\(cap)[protocol=https]+ba[protocol=https]/" + original
    }

    func runDownload(_ proc: Process, retryOnForbidden: Bool, allowAlternateStream: Bool = false,
                     browserCookieFallbackHost: String? = nil,
                     chromeBlocked: Bool = false,
                     onProgress: @escaping (Double?, String?) -> Void,
                     onFinish: @escaping (DownloadResult) -> Void) {
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        process = proc

        do {
            try proc.run()
        } catch {
            process = nil
            onFinish(.failure("启动失败：\(error.localizedDescription)"))
            return
        }

        DispatchQueue.global().async {
            var finalName = ""
            var tail: [String] = []   // 保留最后若干行用于报错
            var lastError = ""        // 单独记下 ERROR 行，报错时优先展示
            var cookieWarning = ""    // 保留 Chrome Cookie 读取/钥匙串/TCC 告警
            var buffer = Data()

            func handleLine(_ raw: String) {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                tail.append(trimmed)
                if tail.count > 20 { tail.removeFirst() }
                let lower = trimmed.lowercased()
                if lower.contains("find-generic-password failed")
                    || lower.contains("cannot decrypt v10 cookies")
                    || lower.contains("failed to decrypt cookie") {
                    cookieWarning = "Chrome Keychain access failed"
                } else if lower.contains("could not find chrome cookies database")
                    || (lower.contains("operation not permitted")
                        && (lower.contains("chrome") || lower.contains("cookies") || lower.contains("google/chrome"))) {
                    cookieWarning = "Chrome data access denied"
                }
                if trimmed.hasPrefix("ERROR") || trimmed.contains("Got error:") || trimmed.contains("Giving up after") {
                    lastError = trimmed
                }
                if trimmed.hasPrefix("VG_FILE:") {
                    finalName = (String(trimmed.dropFirst(8)) as NSString).lastPathComponent
                    return
                }
                if let name = Self.parseDestination(trimmed) { finalName = name }

                if let pct = Self.parsePercent(trimmed) {
                    onProgress(pct, Privacy.clean(trimmed))
                } else if trimmed.hasPrefix("[") || trimmed.hasPrefix("ERROR") {
                    onProgress(nil, Privacy.clean(trimmed))
                }
            }

            // 同时读取 \r 进度和 \n 日志，退出前处理没有分隔符的最后一行。
            let handle = pipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let idx = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                    let lineData = buffer.subdata(in: buffer.startIndex..<idx)
                    buffer.removeSubrange(buffer.startIndex...idx)
                    if let line = String(data: lineData, encoding: .utf8) { handleLine(line) }
                }
            }
            if let line = String(data: buffer, encoding: .utf8) { handleLine(line) }
            proc.waitUntilExit()

            Task { @MainActor in
                guard self.process === proc else { return }
                self.process = nil
                let combinedOutput = (tail + (lastError.isEmpty ? [] : [lastError])).joined(separator: "\n")
                let baseFailure = !lastError.isEmpty ? lastError : tail.suffix(6).joined(separator: "\n")
                let failureDetail: String
                if !cookieWarning.isEmpty && !baseFailure.contains(cookieWarning) {
                    failureDetail = baseFailure.isEmpty ? cookieWarning : "\(cookieWarning)\n\(baseFailure)"
                } else {
                    failureDetail = baseFailure
                }
                if proc.terminationStatus == 0 {
                    onFinish(.success(finalName.isEmpty ? "下载完成" : finalName))
                } else if chromeBlocked && DownloadErrorClassifier.classify(failureDetail, chromeFallbackEnabled: true).category == .needsLogin {
                    let targetHost = URL(string: proc.arguments?.last ?? "")?.host ?? ""
                    if case .readable(let spec) = Self.chromeAccessState(forHost: targetHost) {
                        let retry = Process()
                        retry.executableURL = proc.executableURL
                        var args = proc.arguments ?? []
                        let cookieArgs = ["--cookies-from-browser", spec]
                        if let sep = args.firstIndex(of: "--") {
                            args.insert(contentsOf: cookieArgs, at: sep)
                        } else if !args.isEmpty {
                            args.insert(contentsOf: cookieArgs, at: args.count - 1)
                        } else {
                            args = cookieArgs
                        }
                        retry.arguments = args
                        retry.environment = proc.environment
                        onProgress(-1, "检测到需要登录，正在读取 Chrome 登录态重试…")
                        self.runDownload(retry, retryOnForbidden: retryOnForbidden, allowAlternateStream: allowAlternateStream,
                                         browserCookieFallbackHost: nil, chromeBlocked: false, onProgress: onProgress, onFinish: onFinish)
                    } else {
                        let detail = failureDetail.lowercased().contains("chrome data access denied")
                            ? failureDetail
                            : "Chrome data access denied\n\(failureDetail)"
                        onFinish(.failure(Privacy.clean(detail)))
                    }
                } else if let fallbackHost = browserCookieFallbackHost,
                          DownloadErrorClassifier.classify(failureDetail, chromeFallbackEnabled: true).category == .needsLogin {
                    switch Self.chromeAccessState(forHost: fallbackHost) {
                    case .permissionDenied:
                        let detail = failureDetail.lowercased().contains("chrome data access denied")
                            ? failureDetail
                            : "Chrome data access denied\n\(failureDetail)"
                        onFinish(.failure(Privacy.clean(detail)))
                    case .readable(let spec):
                        let retry = Process()
                        retry.executableURL = proc.executableURL
                        var args = proc.arguments ?? []
                        let cookieArgs = ["--cookies-from-browser", spec]
                        if let sep = args.firstIndex(of: "--") {
                            args.insert(contentsOf: cookieArgs, at: sep)
                        } else if !args.isEmpty {
                            args.insert(contentsOf: cookieArgs, at: args.count - 1)
                        } else {
                            args = cookieArgs
                        }
                        retry.arguments = args
                        retry.environment = proc.environment
                        onProgress(-1, "检测到需要登录，正在读取 Chrome 登录态重试…")
                        self.runDownload(retry, retryOnForbidden: retryOnForbidden, allowAlternateStream: allowAlternateStream,
                                         browserCookieFallbackHost: nil, chromeBlocked: false, onProgress: onProgress, onFinish: onFinish)
                    case .notInstalled:
                        let retry = Process()
                        retry.executableURL = proc.executableURL
                        var args = proc.arguments ?? []
                        let cookieArgs = ["--cookies-from-browser", "chrome"]
                        if let sep = args.firstIndex(of: "--") {
                            args.insert(contentsOf: cookieArgs, at: sep)
                        } else if !args.isEmpty {
                            args.insert(contentsOf: cookieArgs, at: args.count - 1)
                        } else {
                            args = cookieArgs
                        }
                        retry.arguments = args
                        retry.environment = proc.environment
                        onProgress(-1, "检测到需要登录，正在读取 Chrome 登录态重试…")
                        self.runDownload(retry, retryOnForbidden: retryOnForbidden, allowAlternateStream: allowAlternateStream,
                                         browserCookieFallbackHost: nil, chromeBlocked: false, onProgress: onProgress, onFinish: onFinish)
                    }
                } else if retryOnForbidden && Self.canRetryTransfer(combinedOutput) {
                    let retry = Process()
                    retry.executableURL = proc.executableURL
                    var args = proc.arguments ?? []
                    if allowAlternateStream, let index = args.firstIndex(of:"-f"), index + 1 < args.count {
                        let original = args[index + 1]
                        args[index + 1] = Self.httpsFallback(original)
                    }
                    retry.arguments = args
                    retry.environment = proc.environment
                    if let input = proc.standardInput as? FileHandle {
                        try? input.seek(toOffset:0)
                        retry.standardInput = input
                    }
                    onProgress(-1, allowAlternateStream ? "连接中断，正在重试，画质可能降低…" : "连接中断，正在按原格式重试…")
                    self.runDownload(retry, retryOnForbidden: false, onProgress: onProgress, onFinish: onFinish)
                } else if !failureDetail.isEmpty {
                    onFinish(.failure(Privacy.clean(failureDetail)))
                } else {
                    onFinish(.failure("下载失败（退出码 \(proc.terminationStatus)）"))
                }
            }
        }
    }

    // 探测真实格式列表或合集分集信息（--dump-single-json）
    func probe(url: String, flatPlaylist: Bool) async throws -> MediaProbeResult {
        guard let ytDlp = ytDlpPath() else {
            throw NSError(domain: "VideoGrab", code: 1, userInfo: [NSLocalizedDescriptionKey: "找不到 yt-dlp，请重新构建 App。"])
        }
        let normalized = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedURL = URL(string: normalized)
        let host = parsedURL?.host ?? ""
        if !flatPlaylist, Sites.isXinpianchang(host) {
            return try await XinpianchangResolver.probe(url: normalized)
        }

        let proxy: [String]? = await withCheckedContinuation { continuation in
            proxyArgs(forHost: host) { p in
                continuation.resume(returning: p)
            }
        }
        guard let proxy else {
            throw NSError(domain: "VideoGrab", code: 2, userInfo: [NSLocalizedDescriptionKey: "YouTube 等国外站点需要本地代理（Clash 等）。请先启动代理，或确认端口为 7897/7890。"])
        }

        var args = ["--dump-single-json", "--no-warnings", "--socket-timeout", "25"]
        args.append(flatPlaylist ? "--flat-playlist" : "--no-playlist")
        let auth = try credentials(host:host)
        args += ["--ignore-config"] + auth.args
        let input = try auth.record?.descriptor()
        args += proxy
        args += ["--", normalized]

        let env = cleanedEnv()
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: ytDlp)
                proc.arguments = args
                proc.standardInput = input
                proc.environment = env
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                // Drain stderr alongside stdout so a noisy extractor cannot fill its pipe and hang.
                let errorReader = Task.detached { errPipe.fileHandleForReading.readDataToEndOfFile() }
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                Task {
                    let errData = await errorReader.value

                    if proc.terminationStatus == 0,
                       let parsed = MediaFormatParser.parseProbeJSON(outData, fallbackBaseURL: parsedURL) {
                        continuation.resume(returning: parsed)
                    } else {
                        let errStr = String(data: errData, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        var msg = errStr.isEmpty ? "解析格式失败（退出码 \(proc.terminationStatus)）" : errStr
                        if auth.chromeBlocked && DownloadErrorClassifier.classify(msg, chromeFallbackEnabled: true).category == .needsLogin {
                            msg = "Chrome data access denied\n\(msg)"
                        }
                        continuation.resume(throwing: NSError(domain: "VideoGrab", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: Privacy.clean(msg)]))
                    }
                }
            }
        }
    }

    // 直链下载（新片场等预签名 URL 或嗅探到的直链）：用 URLSession 按字节原样请求
    func downloadDirect(mp4: String, title: String, quality: Quality, saveDir: URL,
                        selectedFormat: MediaFormat? = nil,
                        referer: String? = "https://www.xinpianchang.com/",
                        headers: [String: String] = [:],
                        forceDirectConnection: Bool = true,
                        proxyURL: String? = nil,
                        onProgress: @escaping (Double?, String?) -> Void,
                        onFinish: @escaping (DownloadResult) -> Void) {
        let ext: String
        if quality == .audio {
            ext = "mp3"
        } else {
            let pathExt = URL(string: mp4)?.pathExtension.lowercased() ?? ""
            ext = ["mp4", "webm", "m4v", "mov"].contains(pathExt) ? pathExt : "mp4"
        }
        let qualityTag = MediaFormatParser.directQualityTag(quality: quality, selectedFormat: selectedFormat)
        let stem = "\(sanitizeFilename(title)) [\(sanitizeFilename(qualityTag))]"
        var dest = saveDir.appendingPathComponent("\(stem).\(ext)")
        var suffix = 1
        while FileManager.default.fileExists(atPath:dest.path) {
            suffix += 1
            dest = saveDir.appendingPathComponent("\(stem) (\(suffix)).\(ext)")
        }
        let ffmpeg: String? = quality == .audio ? ffmpegDir().map { $0 + "/ffmpeg" } : nil
        if quality == .audio && ffmpeg == nil {
            onFinish(.failure("找不到 ffmpeg，无法提取音频。")); return
        }
        if EngineClient.binary != nil {
            var h = headers
            if let referer { h["Referer"] = referer }
            if h["User-Agent"] == nil { h["User-Agent"] = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36" }
            let request = EngineRequest(URL: mp4, Destination: dest.path, Proxy: forceDirectConnection ? "" : (proxyURL ?? ""),
                                        Headers: h, FFmpeg: ffmpeg ?? "", Audio: quality == .audio)
            engine.start(request, progress: onProgress, finish: onFinish)
            return
        }
        let dd = DirectDownloader(referer: referer,
                                  headers: headers,
                                  dest: dest,
                                  audioFFmpeg: ffmpeg,
                                  forceDirectConnection: forceDirectConnection,
                                  proxyURL: proxyURL)
        self.directDownloader = dd
        dd.start(url: mp4, onProgress: onProgress, onFinish: onFinish)
    }

    func cancel() {
        if planProbe?.isRunning == true { planProbe?.terminate() }
        engine.cancel()
        if let process, process.isRunning { process.terminate() }
        process = nil
        directDownloader?.cancel()
        directDownloader = nil
    }

    // MARK: - 内核版本 / 更新

    func coreVersion(_ done: @escaping (String) -> Void) {
        guard let ytDlp = ytDlpPath() else { done("未安装"); return }
        runCapture(exe: ytDlp, args: ["--version"]) { out, _ in
            done(out.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    func updateCore(_ done: @escaping (Bool, String) -> Void) {
        guard let ytDlp = ytDlpPath() else { done(false, "找不到 yt-dlp"); return }
        // yt-dlp -U 从 GitHub 拉更新，属国外站点，走本地代理（探测不到则直连）
        detectLocalProxy { p in
            var args = ["-U"]
            if let p { args += ["--proxy", p] }
            Task { @MainActor [args] in
                self.runCapture(exe: ytDlp, args: args) { out, code in
                    let lines = out.split(whereSeparator: \.isNewline)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let last = Privacy.clean(lines.last ?? "")
                    if code == 0 {
                        if out.localizedCaseInsensitiveContains("is up to date") {
                            done(true, "下载内核已是最新版")
                        } else {
                            done(true, last.isEmpty ? "下载内核已更新" : "下载内核已更新：\(last)")
                        }
                    } else {
                        done(false, last.isEmpty ? "内核更新失败" : "内核更新失败：\(last)")
                    }
                }
            }
        }
    }

    private func runCapture(exe: String, args: [String], done: @escaping (String, Int32) -> Void) {
        let env = cleanedEnv()
        DispatchQueue.global().async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: exe)
            proc.arguments = args
            proc.environment = env
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                done(String(data: data, encoding: .utf8) ?? "", proc.terminationStatus)
            } catch {
                done("执行失败：\(error.localizedDescription)", -1)
            }
        }
    }

    // 直链下载时用真实标题命名，去掉文件系统非法字符
    private func sanitizeFilename(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r")
        let cleaned = s.components(separatedBy: bad).joined(separator: "_")
            .trimmingCharacters(in: .whitespaces)
        var result = String(cleaned.prefix(120))
        while result.utf8.count > 172 { result.removeLast() }
        return result.isEmpty ? "video" : result
    }

    // MARK: - 解析

    nonisolated static func parsePercent(_ line: String) -> Double? {
        // [download]   5.2% of   19.31MiB at ...
        guard line.contains("[download]"), let r = line.range(of: "%") else { return nil }
        let head = line[line.startIndex..<r.lowerBound]
        let numStr = head.reversed().prefix { $0.isNumber || $0 == "." }
        let s = String(numStr.reversed())
        guard let v = Double(s) else { return nil }
        return min(max(v / 100.0, 0), 1)
    }

    nonisolated static func parseDestination(_ line: String) -> String? {
        // [download] Destination: /path/x.mp4   或   [ExtractAudio] Destination: ...
        if let r = line.range(of: "Destination: ") {
            return (String(line[r.upperBound...]) as NSString).lastPathComponent
        }
        // [Merger] Merging formats into "/path/x.mp4"
        if line.contains("Merging formats into") {
            if let first = line.range(of: "\""), let last = line.range(of: "\"", options: .backwards),
               first.upperBound <= last.lowerBound {
                return (String(line[first.upperBound..<last.lowerBound]) as NSString).lastPathComponent
            }
        }
        return nil
    }

    nonisolated static func parseSpeed(_ line: String) -> String? {
        let pattern: String
        if line.contains("[download]") {
            pattern = #"at\s+([0-9]+(?:\.[0-9]+)?\s*[KMGTP]?i?B/s)"#
        } else if line.contains("下载中") {
            pattern = #"([0-9]+(?:\.[0-9]+)?\s*[KMGTP]?i?B/s)"#
        } else {
            return nil
        }
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = line as NSString
        guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
    }
}
