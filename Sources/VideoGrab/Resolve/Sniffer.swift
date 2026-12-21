import Foundation

/// 网页嗅探到的媒体资源。
struct SniffedMedia: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case hls
        case dash
        case direct
    }

    let url: String
    let kind: Kind
    let title: String?
    let referer: String
    let userAgent: String
    let cookies: String?
}

/// 两段式网页视频嗅探器：
/// 1) 直接拉取页面 HTML 扫描 `<video>/<source>` 与内联播放器配置里的 m3u8/mpd/mp4；
/// 2) 找不到时启动本机无头 Chromium（CDP），静音加载页面监听网络请求（默认 30 秒上限）。
enum Sniffer {
    static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private static let nonMediaExtensions: Set<String> = [
        "ts", "m4s", "jpg", "jpeg", "png", "gif", "webp", "svg", "ico",
        "js", "mjs", "css", "vtt", "srt", "ass", "json", "xml", "woff", "woff2", "ttf", "html", "htm"
    ]

    private static let directExtensions: Set<String> = ["mp4", "webm", "m4v", "mov"]

    /// 判断 URL / MIME 是否属于目标媒体流或视频直链（过滤分片与静态资源）。
    static func classifyMedia(url: String, mimeType: String? = nil) -> SniffedMedia.Kind? {
        let lowerURL = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lowerURL.hasPrefix("http://") || lowerURL.hasPrefix("https://") else { return nil }

        let beforeFragment = lowerURL.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? lowerURL
        let pathOnly = beforeFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? beforeFragment
        let ext = (pathOnly as NSString).pathExtension

        if nonMediaExtensions.contains(ext) {
            return nil
        }

        let mime = mimeType?.lowercased() ?? ""
        if mime.contains("mp2t") || mime.hasPrefix("image/") || mime.contains("javascript") || mime.contains("text/css") {
            return nil
        }

        if ext == "m3u8" || mime.contains("mpegurl") {
            return .hls
        }
        if ext == "mpd" || mime.contains("dash+xml") {
            return .dash
        }
        if directExtensions.contains(ext) || mime.contains("video/mp4") || mime.contains("video/webm") || mime.contains("video/quicktime") {
            return .direct
        }
        return nil
    }

    /// 从 HTML 提取页面标题（优先 `og:title`，回退 `<title>`）。
    static func extractTitle(from html: String) -> String? {
        let patterns = [
            #"<meta\b[^>]*\bproperty\s*=\s*["']og:title["'][^>]*\bcontent\s*=\s*["']([^"']+)["']"#,
            #"<meta\b[^>]*\bcontent\s*=\s*["']([^"']+)["'][^>]*\bproperty\s*=\s*["']og:title["']"#,
            #"<title[^>]*>\s*([^<]+?)\s*</title>"#,
        ]
        let ns = html as NSString
        for pattern in patterns {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
                  let m = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
                  m.numberOfRanges >= 2 else { continue }
            let raw = ns.substring(with: m.range(at: 1))
            let cleaned = decodeHTMLEntities(raw)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return cleaned
            }
        }
        return nil
    }

    /// 第一段：从网页源码提取直链或流媒体清单。
    static func extractFromHTML(_ html: String, pageURL: URL) -> [SniffedMedia] {
        let title = extractTitle(from: html)
        let normalized = html
            .replacingOccurrences(of: #"\/"#, with: "/")
            .replacingOccurrences(of: #"\u002F"#, with: "/", options: .caseInsensitive)
            .replacingOccurrences(of: #"\u0026"#, with: "&", options: .caseInsensitive)
            .replacingOccurrences(of: "&amp;", with: "&")

        var candidates: [(url: String, kind: SniffedMedia.Kind)] = []
        var seen = Set<String>()

        func appendCandidate(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.lowercased().hasPrefix("blob:"),
                  !trimmed.lowercased().hasPrefix("data:") else { return }

            let resolved: String
            if trimmed.hasPrefix("//") {
                resolved = "\(pageURL.scheme ?? "https"):\(trimmed)"
            } else if let abs = URL(string: trimmed, relativeTo: pageURL)?.absoluteURL.absoluteString {
                resolved = abs
            } else {
                resolved = trimmed
            }

            guard let kind = classifyMedia(url: resolved) else { return }
            if seen.insert(resolved).inserted {
                candidates.append((resolved, kind))
            }
        }

        // 1. 先扫 <video src=...> 与 <source src=...>
        let tagPattern = #"<(?:video|source)\b[^>]*\bsrc\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s"'<>]+))"#
        if let tagRe = try? NSRegularExpression(pattern: tagPattern, options: [.caseInsensitive]) {
            let ns = normalized as NSString
            for m in tagRe.matches(in: normalized, range: NSRange(location: 0, length: ns.length)) {
                for idx in 1..<m.numberOfRanges {
                    let r = m.range(at: idx)
                    if r.location != NSNotFound {
                        appendCandidate(ns.substring(with: r))
                        break
                    }
                }
            }
        }

        // 2. 再扫正文或播放器 JSON 里的直链 / 清单 URL
        let urlPattern = #"(?:https?:)?//[^\s"'<>\\]+?\.(?:m3u8|mpd|mp4|webm|m4v|mov)(?:[?#][^\s"'<>\\]*)?"#
        if let urlRe = try? NSRegularExpression(pattern: urlPattern, options: [.caseInsensitive]) {
            let ns = normalized as NSString
            for m in urlRe.matches(in: normalized, range: NSRange(location: 0, length: ns.length)) {
                appendCandidate(ns.substring(with: m.range))
            }
        }

        // 优先返回流媒体清单（hls/dash），其次直链（mp4/webm）
        let ordered = candidates.sorted { lhs, rhs in
            priority(for: lhs.kind) < priority(for: rhs.kind)
        }

        return ordered.map {
            SniffedMedia(
                url: $0.url,
                kind: $0.kind,
                title: title,
                referer: pageURL.absoluteString,
                userAgent: defaultUserAgent,
                cookies: nil
            )
        }
    }

    /// 仅当 yt-dlp 报“不支持该 URL / 找不到视频格式”时才触发嗅探兜底；代理、登录、403、DRM 错误不走嗅探。
    static func shouldFallbackToSniffer(forError errorMessage: String) -> Bool {
        let lower = errorMessage.lowercased()
        let blockedKeywords = [
            "http error 401", "http error 403", "forbidden", "unauthorized",
            "sign in", "login", "cookies", "drm", "proxy", "需要本地代理"
        ]
        if blockedKeywords.contains(where: { lower.contains($0) }) {
            return false
        }
        let fallbackKeywords = [
            "unsupported url",
            "no video formats found",
            "no video could be found",
            "unable to extract",
            "no media found",
        ]
        return fallbackKeywords.contains(where: { lower.contains($0) })
    }

    /// 查找本机可用的 Chromium 系浏览器可执行文件。
    static func findChromiumBinary() -> String? {
        let candidates = [
            "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
            "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
            "/Applications/Chromium.app/Contents/MacOS/Chromium",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// 执行两段式网页资源嗅探：先 HTML 扫描，再无头浏览器抓包。
    static func sniff(url: URL, proxyURL: String? = nil, timeoutSeconds: TimeInterval = 30) async -> SniffedMedia? {
        if let htmlHit = await sniffHTML(url: url, proxyURL: proxyURL) {
            return htmlHit
        }
        if Task.isCancelled { return nil }
        return await sniffWithHeadlessBrowser(url: url, proxyURL: proxyURL, timeoutSeconds: timeoutSeconds)
    }

    // MARK: - Stage 1: HTML 扫描

    private static func sniffHTML(url: URL, proxyURL: String?) async -> SniffedMedia? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 20

        let host = (url.host ?? "").lowercased()
        if Sites.isCNHost(host) || host == "127.0.0.1" || host == "localhost" || host == "::1" {
            cfg.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: 0,
                kCFNetworkProxiesHTTPSEnable as String: 0,
            ]
        } else if let proxyDict = proxyDictionary(from: proxyURL) {
            cfg.connectionProxyDictionary = proxyDict
        }

        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.setValue(defaultUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<400).contains(http.statusCode) else {
                return nil
            }
            guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                return nil
            }
            return extractFromHTML(html, pageURL: url).first
        } catch {
            return nil
        }
    }

    // MARK: - Stage 2: 无头 Chromium CDP 嗅探

    private static func sniffWithHeadlessBrowser(url: URL, proxyURL: String?, timeoutSeconds: TimeInterval) async -> SniffedMedia? {
        guard let browserPath = findChromiumBinary() else { return nil }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoGrab-Sniff-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: browserPath)
        var args = [
            "--headless=new",
            "--remote-debugging-port=0",
            "--user-data-dir=\(tempDir.path)",
            "--mute-audio",
            "--autoplay-policy=no-user-gesture-required",
            "--disable-gpu",
            "--no-first-run",
            "--no-default-browser-check",
            "--disable-extensions",
        ]
        let host = url.host ?? ""
        if !Sites.isCNHost(host), let proxyURL, !proxyURL.isEmpty {
            args.append("--proxy-server=\(proxyURL)")
        }
        args.append("about:blank")
        proc.arguments = args

        let stderrPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = stderrPipe

        let guardBox = BrowserProcessGuard(process: proc, tempDir: tempDir)
        defer { guardBox.cleanup() }

        return await withTaskCancellationHandler {
            do {
                try proc.run()
            } catch {
                return nil
            }

            let deadline = Date().addingTimeInterval(timeoutSeconds)
            guard let port = await waitForDevToolsPort(pipe: stderrPipe, deadline: min(deadline, Date().addingTimeInterval(8))) else {
                return nil
            }
            if Task.isCancelled { return nil }

            // 本地 CDP 连接必须禁用代理，避免 Clash 劫持 127.0.0.1
            let localCfg = URLSessionConfiguration.ephemeral
            localCfg.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: 0,
                kCFNetworkProxiesHTTPSEnable as String: 0,
            ]
            localCfg.timeoutIntervalForRequest = 5
            let localSession = URLSession(configuration: localCfg)
            defer { localSession.finishTasksAndInvalidate() }

            guard let wsURL = await fetchPageWebSocketURL(port: port, session: localSession) else {
                return nil
            }
            if Task.isCancelled { return nil }

            let ws = localSession.webSocketTask(with: wsURL)
            ws.resume()
            defer { ws.cancel(with: .goingAway, reason: nil) }

            do {
                try await sendCDP(ws, id: 1, method: "Network.enable", params: [:])
                try await sendCDP(ws, id: 2, method: "Page.enable", params: [:])
                try await sendCDP(ws, id: 3, method: "Page.navigate", params: ["url": url.absoluteString])
            } catch {
                return nil
            }

            var captured: (url: String, kind: SniffedMedia.Kind, referer: String, userAgent: String)?
            var requestHeadersByID: [String: [String: String]] = [:]

            while Date() < deadline && !Task.isCancelled {
                let remaining = max(0.2, deadline.timeIntervalSinceNow)
                guard let message = await receiveCDPMessage(ws, timeout: min(remaining, 2.0)) else {
                    if Date() >= deadline { break }
                    continue
                }
                guard let method = message["method"] as? String,
                      let params = message["params"] as? [String: Any] else {
                    continue
                }

                if method == "Network.requestWillBeSent",
                   let reqID = params["requestId"] as? String,
                   let req = params["request"] as? [String: Any],
                   let reqURL = req["url"] as? String {
                    let headers = stringifyHeaders(req["headers"] as? [String: Any])
                    requestHeadersByID[reqID] = headers
                    if let kind = classifyMedia(url: reqURL) {
                        captured = (
                            url: reqURL,
                            kind: kind,
                            referer: headerValue("referer", in: headers) ?? url.absoluteString,
                            userAgent: headerValue("user-agent", in: headers) ?? defaultUserAgent
                        )
                        break
                    }
                } else if method == "Network.responseReceived",
                          let reqID = params["requestId"] as? String,
                          let resp = params["response"] as? [String: Any],
                          let respURL = resp["url"] as? String {
                    let mime = resp["mimeType"] as? String
                    if let kind = classifyMedia(url: respURL, mimeType: mime) {
                        let headers = requestHeadersByID[reqID] ?? [:]
                        captured = (
                            url: respURL,
                            kind: kind,
                            referer: headerValue("referer", in: headers) ?? url.absoluteString,
                            userAgent: headerValue("user-agent", in: headers) ?? defaultUserAgent
                        )
                        break
                    }
                }
            }

            guard let hit = captured else { return nil }
            let cookies = await fetchCookies(ws, urls: [hit.url])
            return SniffedMedia(
                url: hit.url,
                kind: hit.kind,
                title: nil,
                referer: hit.referer,
                userAgent: hit.userAgent,
                cookies: cookies
            )
        } onCancel: {
            guardBox.cleanup()
        }
    }

    // MARK: - CDP & 辅助

    private final class BrowserProcessGuard: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private let tempDir: URL
        private var cleaned = false

        init(process: Process, tempDir: URL) {
            self.process = process
            self.tempDir = tempDir
        }

        func cleanup() {
            lock.lock()
            let already = cleaned
            cleaned = true
            lock.unlock()
            guard !already else { return }

            if process.isRunning {
                process.terminate()
            }
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private static func waitForDevToolsPort(pipe: Pipe, deadline: Date) async -> Int? {
        let handle = pipe.fileHandleForReading
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var buffer = ""
                let re = try? NSRegularExpression(pattern: #"DevTools listening on ws://127\.0\.0\.1:(\d+)"#)
                while Date() < deadline {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    if let text = String(data: chunk, encoding: .utf8) {
                        buffer += text
                        if let re {
                            let ns = buffer as NSString
                            if let m = re.firstMatch(in: buffer, range: NSRange(location: 0, length: ns.length)),
                               m.numberOfRanges >= 2,
                               let port = Int(ns.substring(with: m.range(at: 1))) {
                                continuation.resume(returning: port)
                                return
                            }
                        }
                    }
                }
                continuation.resume(returning: nil)
            }
        }
    }

    private static func fetchPageWebSocketURL(port: Int, session: URLSession) async -> URL? {
        guard let listURL = URL(string: "http://127.0.0.1:\(port)/json/list") else { return nil }
        for _ in 0..<8 {
            if let (data, _) = try? await session.data(from: listURL),
               let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
               let page = items.first(where: { ($0["type"] as? String) == "page" }),
               let wsStr = page["webSocketDebuggerUrl"] as? String,
               let wsURL = URL(string: wsStr) {
                return wsURL
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        if let newURL = URL(string: "http://127.0.0.1:\(port)/json/new?about:blank") {
            var req = URLRequest(url: newURL)
            req.httpMethod = "PUT"
            if let (data, _) = try? await session.data(for: req),
               let item = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let wsStr = item["webSocketDebuggerUrl"] as? String,
               let wsURL = URL(string: wsStr) {
                return wsURL
            }
        }
        return nil
    }

    private static func sendCDP(_ ws: URLSessionWebSocketTask, id: Int, method: String, params: [String: Any]) async throws {
        let payload: [String: Any] = ["id": id, "method": method, "params": params]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let str = String(data: data, encoding: .utf8) ?? "{}"
        try await ws.send(.string(str))
    }

    private static func receiveCDPMessage(_ ws: URLSessionWebSocketTask, timeout: TimeInterval) async -> [String: Any]? {
        await withTaskGroup(of: [String: Any]?.self) { group in
            group.addTask {
                guard let msg = try? await ws.receive() else { return nil }
                switch msg {
                case .string(let s):
                    return (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
                case .data(let d):
                    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
                @unknown default:
                    return nil
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func fetchCookies(_ ws: URLSessionWebSocketTask, urls: [String]) async -> String? {
        do {
            try await sendCDP(ws, id: 4, method: "Network.getCookies", params: ["urls": urls])
        } catch {
            return nil
        }
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            guard let msg = await receiveCDPMessage(ws, timeout: 0.8) else { continue }
            if (msg["id"] as? Int) == 4,
               let result = msg["result"] as? [String: Any],
               let cookies = result["cookies"] as? [[String: Any]] {
                let pairs = cookies.compactMap { c -> String? in
                    guard let name = c["name"] as? String, let val = c["value"] as? String else { return nil }
                    return "\(name)=\(val)"
                }
                return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
            }
        }
        return nil
    }

    private static func priority(for kind: SniffedMedia.Kind) -> Int {
        switch kind {
        case .hls: return 0
        case .dash: return 1
        case .direct: return 2
        }
    }

    private static func stringifyHeaders(_ raw: [String: Any]?) -> [String: String] {
        guard let raw else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in raw {
            if let s = v as? String { out[k] = s }
        }
        return out
    }

    private static func headerValue(_ name: String, in headers: [String: String]) -> String? {
        let target = name.lowercased()
        return headers.first { $0.key.lowercased() == target }?.value
    }

    static func proxyDictionary(from proxyURL: String?) -> [String: Any]? {
        guard let proxyURL,
              let u = URL(string: proxyURL),
              let host = u.host,
              let port = u.port else { return nil }
        return [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: host,
            kCFNetworkProxiesHTTPPort as String: port,
            kCFNetworkProxiesHTTPSEnable as String: 1,
            kCFNetworkProxiesHTTPSProxy as String: host,
            kCFNetworkProxiesHTTPSPort as String: port,
        ]
    }

    private static func decodeHTMLEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}
