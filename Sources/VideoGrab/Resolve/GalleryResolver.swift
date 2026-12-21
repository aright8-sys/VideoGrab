import Foundation

/// 图文帖中的单张图片（支持原图与实况图标记）。
struct GalleryImage: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let index: Int
    let previewURL: String
    let originalURL: String
    let isLivePhoto: Bool
    let liveVideoURL: String?
}

/// 图文帖解析结果。
struct GalleryPost: Equatable, Sendable {
    let site: String
    let title: String
    let author: String?
    let sourceURL: String
    let images: [GalleryImage]
}

/// 图文帖解析与原图批量下载（小红书 / X / Instagram）。
enum GalleryResolver {
    enum GalleryError: LocalizedError {
        case unsupportedSite
        case network(String)
        case noImagesFound

        var errorDescription: String? {
            switch self {
            case .unsupportedSite: return "当前链接不属于支持图文解析的站点（小红书 / X / Instagram）。"
            case .network(let m):  return "拉取图文页面失败：\(m)"
            case .noImagesFound:   return "页面中未发现可提取的图片（可能需要先登录或该帖为纯视频）。"
            }
        }
    }

    static let xHosts = ["x.com", "twitter.com"]

    static func supports(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return Sites.isXiaohongshu(host) || Sites.matches(host, xHosts) || Sites.isInstagram(host)
    }

    /// 小红书图片去缩放/水印后缀，还原原图地址。
    static func upgradeXiaohongshuImageToOriginal(_ rawURL: String) -> String {
        var s = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("http://") {
            s = "https://" + s.dropFirst("http://".count)
        }
        if let qIdx = s.firstIndex(of: "?"), s[qIdx...].contains("imageView2") {
            s = String(s[..<qIdx])
        }
        if let bangIdx = s.lastIndex(of: "!") {
            let suffix = s[bangIdx...].lowercased()
            if suffix.hasPrefix("!nd_") || suffix.hasPrefix("!prv_") || suffix.hasPrefix("!wm_") {
                s = String(s[..<bangIdx])
            }
        }
        return s
    }

    /// X (Twitter) 图片替换为 `name=orig` 原图地址。
    static func upgradeXImageToOriginal(_ rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var comps = URLComponents(string: trimmed) else { return trimmed }
        var items = comps.queryItems ?? []
        if let idx = items.firstIndex(where: { $0.name.lowercased() == "name" }) {
            items[idx].value = "orig"
        } else {
            if !items.contains(where: { $0.name.lowercased() == "format" }) {
                items.append(URLQueryItem(name: "format", value: "jpg"))
            }
            items.append(URLQueryItem(name: "name", value: "orig"))
        }
        comps.queryItems = items
        return comps.string ?? trimmed
    }

    static func parseHTML(_ html: String, pageURL: URL) -> GalleryPost? {
        let host = (pageURL.host ?? "").lowercased()
        if Sites.isXiaohongshu(host) {
            return parseXiaohongshu(html: html, pageURL: pageURL)
        }
        if Sites.matches(host, xHosts) {
            return parseX(html: html, pageURL: pageURL)
        }
        if Sites.isInstagram(host) {
            return parseInstagram(html: html, pageURL: pageURL)
        }
        return nil
    }

    static func parseXiaohongshu(html: String, pageURL: URL) -> GalleryPost? {
        let normalized = decodeEscapes(html)
        let title = Sniffer.extractTitle(from: normalized) ?? "小红书图文"
        let author = captureFirst(#""nickname"\s*:\s*"([^"]+)""#, in: normalized)

        var rawItems: [(preview: String, liveVideo: String?)] = []
        var seenOriginal = Set<String>()

        // 优先从 imageList 块里按条目提取（可识别实况图伴生视频）
        let itemPatterns = [
            #""(?:urlDefault|urlPre)"\s*:\s*"(https?://[^"]+)"([^}]*)"#,
        ]
        for pattern in itemPatterns {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = normalized as NSString
            for m in re.matches(in: normalized, range: NSRange(location: 0, length: ns.length)) {
                guard m.numberOfRanges >= 2 else { continue }
                let preview = ns.substring(with: m.range(at: 1))
                let trailing = m.numberOfRanges >= 3 ? ns.substring(with: m.range(at: 2)) : ""
                let live = captureFirst(#"(https?://[^"'\s]+\.(?:mp4|mov)(?:\?[^"'\s]*)?)"#, in: trailing)
                let orig = upgradeXiaohongshuImageToOriginal(preview)
                if seenOriginal.insert(orig).inserted {
                    rawItems.append((preview, live))
                }
            }
        }

        // 回退：扫描页面内 xhscdn 图床直链或 og:image
        if rawItems.isEmpty {
            let fallbackPatterns = [
                #"(https?://[^\s"'<>]+?xhscdn\.com[^\s"'<>]+)"#,
                #"<meta\b[^>]*\bproperty\s*=\s*["']og:image["'][^>]*\bcontent\s*=\s*["']([^"']+)["']"#,
            ]
            for pattern in fallbackPatterns {
                for match in captureAll(pattern, in: normalized) {
                    let orig = upgradeXiaohongshuImageToOriginal(match)
                    if seenOriginal.insert(orig).inserted {
                        rawItems.append((match, nil))
                    }
                }
            }
        }

        guard !rawItems.isEmpty else { return nil }
        let images = rawItems.enumerated().map { idx, item in
            let orig = upgradeXiaohongshuImageToOriginal(item.preview)
            return GalleryImage(
                id: "xhs-\(idx)",
                index: idx + 1,
                previewURL: item.preview,
                originalURL: orig,
                isLivePhoto: item.liveVideo != nil,
                liveVideoURL: item.liveVideo
            )
        }
        return GalleryPost(site: "小红书", title: title, author: author, sourceURL: pageURL.absoluteString, images: images)
    }

    static func parseX(html: String, pageURL: URL) -> GalleryPost? {
        let normalized = decodeEscapes(html)
        let title = Sniffer.extractTitle(from: normalized) ?? "X 图文帖"
        let mediaURLs = captureAll(#"(https?://pbs\.twimg\.com/media/[^\s"'<>\\]+)"#, in: normalized)

        var seen = Set<String>()
        var images: [GalleryImage] = []
        for raw in mediaURLs {
            let orig = upgradeXImageToOriginal(raw)
            let dedupKey = orig.split(separator: "?", maxSplits: 1).first.map(String.init) ?? orig
            if seen.insert(dedupKey).inserted {
                let idx = images.count
                images.append(GalleryImage(
                    id: "x-\(idx)",
                    index: idx + 1,
                    previewURL: raw,
                    originalURL: orig,
                    isLivePhoto: false,
                    liveVideoURL: nil
                ))
            }
        }
        guard !images.isEmpty else { return nil }
        return GalleryPost(site: "X", title: title, author: nil, sourceURL: pageURL.absoluteString, images: images)
    }

    static func parseInstagram(html: String, pageURL: URL) -> GalleryPost? {
        let normalized = decodeEscapes(html)
        let title = Sniffer.extractTitle(from: normalized) ?? "Instagram 图文帖"
        var candidates = captureAll(#""display_url"\s*:\s*"(https?://[^"]+)""#, in: normalized)
        if candidates.isEmpty {
            candidates = captureAll(#"<meta\b[^>]*\bproperty\s*=\s*["']og:image["'][^>]*\bcontent\s*=\s*["']([^"']+)["']"#, in: normalized)
        }

        var seen = Set<String>()
        var images: [GalleryImage] = []
        for raw in candidates {
            let dedupKey = raw.split(separator: "?", maxSplits: 1).first.map(String.init) ?? raw
            if seen.insert(dedupKey).inserted {
                let idx = images.count
                images.append(GalleryImage(
                    id: "ig-\(idx)",
                    index: idx + 1,
                    previewURL: raw,
                    originalURL: raw,
                    isLivePhoto: false,
                    liveVideoURL: nil
                ))
            }
        }
        guard !images.isEmpty else { return nil }
        return GalleryPost(site: "Instagram", title: title, author: nil, sourceURL: pageURL.absoluteString, images: images)
    }

    // MARK: - 网络拉取与批量保存原图

    static func fetchGallery(url: URL, proxyURL: String?) async throws -> GalleryPost {
        guard supports(url) else { throw GalleryError.unsupportedSite }
        let session = makeSession(for: url, proxyURL: proxyURL)
        defer { session.finishTasksAndInvalidate() }

        if let record = try LoginSite.site(for: url.host ?? "")?.read() {
            for c in record.cookies { session.configuration.httpCookieStorage?.setCookie(c) }
        }
        var req = URLRequest(url: url)
        req.setValue(Sniffer.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        let (data, resp): (Data, URLResponse)
        do {
            (data, resp) = try await session.data(for: req)
        } catch {
            throw GalleryError.network(error.localizedDescription)
        }
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            throw GalleryError.network("HTTP \(http.statusCode)")
        }
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              let post = parseHTML(html, pageURL: url) else {
            throw GalleryError.noImagesFound
        }
        return post
    }

    static func downloadImages(_ images: [GalleryImage],
                               title: String,
                               referer: String,
                               saveDir: URL,
                               proxyURL: String?,
                               forceDirect: Bool = false,
                               onProgress: @Sendable (Int, Int) -> Void) async throws -> [URL] {
        guard !images.isEmpty else { return [] }
        let name = sanitizeFilename(title)
        let folderName = name == "." || name == ".." ? "Photos" : name
        let targetDir = saveDir.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        var saved: [URL] = []
        let total = images.count

        for (offset, image) in images.enumerated() {
            try Task.checkCancellation()
            guard let imgURL = URL(string: image.originalURL) else { continue }
            let session = makeSession(for: imgURL, proxyURL: proxyURL, forceDirect: forceDirect)
            defer { session.finishTasksAndInvalidate() }

            var req = URLRequest(url: imgURL)
            req.setValue(Sniffer.defaultUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue(referer, forHTTPHeaderField: "Referer")

            let (data, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
                throw GalleryError.network("图片 \(offset + 1) 下载失败：HTTP \(http.statusCode)")
            }

            let ext = inferImageExtension(url: imgURL, mimeType: (resp as? HTTPURLResponse)?.mimeType)
            let dest = targetDir.appendingPathComponent(String(format: "%02d.%@", image.index, ext))
            try data.write(to: dest, options: .atomic)
            saved.append(dest)

            // 实况图同时落盘伴生短视频
            if let liveStr = image.liveVideoURL, let liveURL = URL(string: liveStr) {
                var liveReq = URLRequest(url: liveURL)
                liveReq.setValue(Sniffer.defaultUserAgent, forHTTPHeaderField: "User-Agent")
                liveReq.setValue(referer, forHTTPHeaderField: "Referer")
                if let (liveData, liveResp) = try? await session.data(for: liveReq),
                   (liveResp as? HTTPURLResponse)?.statusCode ?? 500 < 400 {
                    let liveExt = liveURL.pathExtension.lowercased() == "mov" ? "mov" : "mp4"
                    let liveDest = targetDir.appendingPathComponent(String(format: "%02d-live.%@", image.index, liveExt))
                    try? liveData.write(to: liveDest, options: .atomic)
                }
            }

            onProgress(offset + 1, total)
        }
        return saved
    }

    // MARK: - 内部工具

    private static func makeSession(for url: URL, proxyURL: String?, forceDirect: Bool = false) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 60
        let host = (url.host ?? "").lowercased()
        if forceDirect || Sites.isCNHost(host) || host == "127.0.0.1" || host == "localhost" || host == "::1" {
            cfg.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: 0,
                kCFNetworkProxiesHTTPSEnable as String: 0,
            ]
        } else if let proxyDict = Sniffer.proxyDictionary(from: proxyURL) {
            cfg.connectionProxyDictionary = proxyDict
        }
        return URLSession(configuration: cfg)
    }

    private static func inferImageExtension(url: URL, mimeType: String?) -> String {
        let pathExt = url.pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "webp", "gif"].contains(pathExt) {
            return pathExt == "jpeg" ? "jpg" : pathExt
        }
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           let fmt = items.first(where: { $0.name.lowercased() == "format" })?.value?.lowercased(),
           ["jpg", "jpeg", "png", "webp"].contains(fmt) {
            return fmt == "jpeg" ? "jpg" : fmt
        }
        let mime = (mimeType ?? "").lowercased()
        if mime.contains("png") { return "png" }
        if mime.contains("webp") { return "webp" }
        if mime.contains("gif") { return "gif" }
        return "jpg"
    }

    private static func sanitizeFilename(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r")
        let cleaned = s.components(separatedBy: bad).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "图文集" : String(cleaned.prefix(90))
    }

    private static func decodeEscapes(_ html: String) -> String {
        html.replacingOccurrences(of: #"\/"#, with: "/")
            .replacingOccurrences(of: #"\u002F"#, with: "/", options: .caseInsensitive)
            .replacingOccurrences(of: #"\u0026"#, with: "&", options: .caseInsensitive)
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func captureFirst(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func captureAll(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard m.numberOfRanges >= 2 else { return nil }
            return ns.substring(with: m.range(at: 1))
        }
    }
}
