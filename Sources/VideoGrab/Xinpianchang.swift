import Foundation

// 解析公开分享页的作品信息和播放器返回的可用清晰度。
enum XinpianchangResolver {
    struct Resolved: Equatable, Sendable {
        let mp4: String
        let title: String
        var referer: String = "https://www.xinpianchang.com/"
        var userAgent: String = XinpianchangResolver.ua
    }

    struct VideoAuth: Equatable, Sendable {
        let vid: String
        let appKey: String
        let token: String?
        let expiredAt: String?
    }

    enum ResolveError: LocalizedError {
        case notArticle, noVid, noFormat, network(String)
        var errorDescription: String? {
            switch self {
            case .notArticle:     return "无法识别新片场作品链接（应形如 xinpianchang.com/a1234567）。"
            case .noVid:          return "解析新片场作品失败，页面结构可能已变化。"
            case .noFormat:       return "未找到可下载的画质（可能是会员专享视频）。"
            case .network(let m): return "解析新片场失败：\(m)"
            }
        }
    }

    static func isXinpianchang(_ host: String) -> Bool {
        Sites.isXinpianchang(host)
    }

    // 移动端 UA：走 H5 分享页与 mod-api，并复用到 CDN 直链下载以匹配 sv=3 签名
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) " +
        "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 Mobile/15E148 Safari/604.1"

    // 每次解析创建独立直连会话：保留分享页种下的 Device_ID / Authorization Cookie 给 mod-api，且不跨任务残留
    private static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 0,
            kCFNetworkProxiesHTTPSEnable as String: 0,
        ]
        cfg.httpCookieAcceptPolicy = .always
        cfg.httpShouldSetCookies = true
        cfg.timeoutIntervalForRequest = 25
        return URLSession(configuration: cfg)
    }

    static func resolve(url: String, quality: Quality,
                        selectedFormat: MediaFormat? = nil,
                        completion: @escaping (Result<Resolved, Error>) -> Void) {
        fetchMediaPayload(url: url) { result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let payload):
                guard let picked = pickMP4(payload.data, quality: quality,
                                           selectedFormat: selectedFormat,
                                           referer: payload.referer) else {
                    completion(.failure(ResolveError.noFormat))
                    return
                }
                completion(.success(picked))
            }
        }
    }

    static func probe(url: String) async throws -> MediaProbeResult {
        try await withCheckedThrowingContinuation { continuation in
            fetchMediaPayload(url: url) { result in
                switch result {
                case .failure(let err):
                    continuation.resume(throwing: err)
                case .success(let payload):
                    guard let parsed = parseProbeResult(payload.data) else {
                        continuation.resume(throwing: ResolveError.noFormat)
                        return
                    }
                    continuation.resume(returning: parsed)
                }
            }
        }
    }

    private static func fetchMediaPayload(url: String,
                                          completion: @escaping (Result<(data: Data, referer: String), Error>) -> Void) {
        guard let id = articleID(from: url) else {
            completion(.failure(ResolveError.notArticle)); return
        }
        let session = makeSession()
        let finish: (Result<(data: Data, referer: String), Error>) -> Void = { result in
            session.finishTasksAndInvalidate()
            completion(result)
        }
        let candidates = [
            "https://h5.xinpianchang.com/article/index.html?id=\(id)",
            "https://www.xinpianchang.com/a\(id)",
        ]
        fetchArticleAuth(candidates: candidates, index: 0, lastError: nil, session: session) { result in
            switch result {
            case .failure(let err):
                finish(.failure(err))
            case .success(let fetched):
                guard let apiURL = mediaAPIURL(for: fetched.auth) else {
                    finish(.failure(ResolveError.noVid)); return
                }
                request(apiURL.absoluteString, referer: fetched.referer, session: session) { mediaData, _, errMsg2 in
                    if let errMsg2 {
                        finish(.failure(ResolveError.network(errMsg2))); return
                    }
                    guard let mediaData else {
                        finish(.failure(ResolveError.noFormat)); return
                    }
                    finish(.success((mediaData, fetched.referer)))
                }
            }
        }
    }

    private static func fetchArticleAuth(candidates: [String], index: Int, lastError: Error?,
                                         session: URLSession,
                                         done: @escaping (Result<(auth: VideoAuth, referer: String), Error>) -> Void) {
        guard index < candidates.count else {
            done(.failure(lastError ?? ResolveError.noVid))
            return
        }
        let share = candidates[index]
        request(share, referer: "https://www.xinpianchang.com/", session: session) { data, finalURL, errMsg in
            if let errMsg {
                fetchArticleAuth(candidates: candidates, index: index + 1,
                                 lastError: ResolveError.network(errMsg),
                                 session: session, done: done)
                return
            }
            guard let data, let html = String(data: data, encoding: .utf8),
                  let auth = extractVidAppKey(html) else {
                fetchArticleAuth(candidates: candidates, index: index + 1,
                                 lastError: ResolveError.noVid,
                                 session: session, done: done)
                return
            }
            done(.success((auth, finalURL ?? share)))
        }
    }

    // MARK: - 解析

    // 支持 .../aXXXXXXX、.../article/XXXXXXX 以及 .../article/index.html?id=XXXXXXX
    static func articleID(from url: String) -> String? {
        if let id = capture(#"/(?:a|article/)(\d{4,})"#, in: url) {
            return id
        }
        if let comps = URLComponents(string: url),
           comps.path.lowercased().contains("/article"),
           let id = comps.queryItems?.first(where: { $0.name == "id" })?.value,
           id.count >= 4,
           id.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return id
        }
        return nil
    }

    // 优先从 __NEXT_DATA__ 的 props.pageProps.detail.video 提取完整鉴权字段；
    // 若页面未包裹 __NEXT_DATA__，回退匹配主作品 "video":{...} 块（不吃 others 推荐位）
    static func extractVidAppKey(_ html: String) -> VideoAuth? {
        if let nextJSON = capture(#"<script[^>]*\bid="__NEXT_DATA__"[^>]*>(.*?)</script>"#,
                                  in: html,
                                  options: [.dotMatchesLineSeparators]),
           let data = nextJSON.data(using: .utf8),
           let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let props = root["props"] as? [String: Any],
           let pageProps = props["pageProps"] as? [String: Any],
           let detail = pageProps["detail"] as? [String: Any],
           let video = detail["video"] as? [String: Any],
           let vid = nonEmptyString(video["vid"]),
           let appKey = nonEmptyString(video["appKey"]) {
            let token = nonEmptyString(video["token"])
            let expiredAt = stringValue(video["expiredAt"])
            return VideoAuth(vid: vid, appKey: appKey, token: token, expiredAt: expiredAt)
        }

        guard let block = capture(#""video"\s*:\s*\{([^}]*)\}"#, in: html) else { return nil }
        guard let vid = capture(#""vid"\s*:\s*"([A-Za-z0-9]+)""#, in: block),
              let appKey = capture(#""appKey"\s*:\s*"([A-Za-z0-9]+)""#, in: block) else { return nil }
        let token = capture(#""token"\s*:\s*"([^"]+)""#, in: block)
        let expiredAt = capture(#""expiredAt"\s*:\s*"?(\d+)"?"#, in: block)
        return VideoAuth(vid: vid, appKey: appKey, token: token, expiredAt: expiredAt)
    }

    static func mediaAPIURL(for auth: VideoAuth) -> URL? {
        var comps = URLComponents(string: "https://mod-api.xinpianchang.com/mod/api/v2/media/\(auth.vid)")
        var items = [URLQueryItem(name: "appKey", value: auth.appKey)]
        if let token = auth.token, !token.isEmpty {
            items.append(URLQueryItem(name: "token", value: token))
        }
        if let expiredAt = auth.expiredAt, !expiredAt.isEmpty {
            items.append(URLQueryItem(name: "expiredAt", value: expiredAt))
        }
        comps?.queryItems = items
        return comps?.url
    }

    static func formatID(for item: [String: Any], height: Int) -> String {
        if let rid = stringValue(item["resourceId"]), !rid.isEmpty {
            return rid
        }
        if let q = nonEmptyString(item["quality"]) {
            return q
        }
        return "\(height)p"
    }

    // 服务端已按 height 分档；4k/1080p 常为会员专享(url 为空)，只选有直链的档位
    static func pickMP4(_ data: Data, quality: Quality,
                        selectedFormat: MediaFormat? = nil,
                        referer: String = "https://www.xinpianchang.com/") -> Resolved? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = obj["data"] as? [String: Any],
              let res = d["resource"] as? [String: Any],
              let prog = res["progressive"] as? [[String: Any]] else { return nil }
        let usable = prog.compactMap { p -> (id: String, height: Int, url: String)? in
            guard let url = nonEmptyString(p["url"]) ?? nonEmptyString(p["backupUrl"]) else { return nil }
            let h = parseInt(p["height"]) ?? 0
            return (formatID(for: p, height: h), h, url)
        }
        guard !usable.isEmpty else { return nil }

        let chosen: (id: String, height: Int, url: String)
        if let selectedFormat, !selectedFormat.isAudioOnly {
            if let exact = usable.first(where: { $0.id == selectedFormat.id }) {
                chosen = exact
            } else if let targetHeight = selectedFormat.height, targetHeight > 0 {
                chosen = usable.filter { $0.height <= targetHeight }.max(by: { $0.height < $1.height })
                    ?? usable.min(by: { $0.height < $1.height })!
            } else {
                chosen = usable.max(by: { $0.height < $1.height })!
            }
        } else {
            let cap: Int
            switch quality {
            case .p720:  cap = 720
            case .p1080: cap = 1080
            case .best, .audio: cap = .max   // 音频也先取最高画质，再由引擎/ffmpeg 抽音轨
            }
            chosen = usable.filter { $0.height <= cap }.max(by: { $0.height < $1.height })
                ?? usable.min(by: { $0.height < $1.height })!
        }

        let title = nonEmptyString(d["title"]) ?? "视频"
        return Resolved(mp4: chosen.url, title: title, referer: referer, userAgent: ua)
    }

    static func parseProbeResult(_ data: Data) -> MediaProbeResult? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = obj["data"] as? [String: Any],
              let res = d["resource"] as? [String: Any],
              let prog = res["progressive"] as? [[String: Any]] else { return nil }

        var formats = prog.compactMap { p -> MediaFormat? in
            guard (nonEmptyString(p["url"]) ?? nonEmptyString(p["backupUrl"])) != nil else { return nil }
            let height = parseInt(p["height"])
            let width = parseInt(p["width"])
            let bitrateKbps = parseDouble(p["bitrate"]).map { $0 / 1000.0 }
            let filesize = parseInt64(p["filesize"])
            let fps = parseFPS(p["fps"])
            let (vcodec, acodec) = parseCodecs(p["codecName"] as? String)
            let mime = (p["mime"] as? String)?.lowercased() ?? "video/mp4"
            let ext = mime.contains("webm") ? "webm" : "mp4"
            let note = nonEmptyString(p["profile"])
            let id = formatID(for: p, height: height ?? 0)
            return MediaFormat(
                id: id,
                ext: ext,
                vcodec: vcodec,
                acodec: acodec,
                width: width,
                height: height,
                fps: fps,
                tbrKbps: bitrateKbps,
                filesizeBytes: filesize,
                dynamicRange: nil,
                formatNote: note,
                isAudioOnly: false,
                isVideoOnly: false
            )
        }
        guard !formats.isEmpty else { return nil }
        formats.sort { lhs, rhs in
            let lh = lhs.height ?? 0
            let rh = rhs.height ?? 0
            if lh != rh { return lh > rh }
            return (lhs.tbrKbps ?? 0) > (rhs.tbrKbps ?? 0)
        }
        let owner = d["owner"] as? [String: Any]
        let uploader = nonEmptyString(owner?["username"])
        return MediaProbeResult(
            title: nonEmptyString(d["title"]) ?? "视频",
            uploader: uploader,
            durationSec: parseDouble(d["duration"]),
            thumbnailURL: nonEmptyString(d["cover"]),
            formats: formats,
            entries: []
        )
    }

    // MARK: - 工具函数

    private static func capture(_ pattern: String, in s: String,
                                options: NSRegularExpression.Options = []) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let s = value as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let s = nonEmptyString(value) { return s }
        if let i = value as? Int { return String(i) }
        if let i = value as? Int64 { return String(i) }
        if let n = value as? NSNumber { return String(n.int64Value) }
        return nil
    }

    private static func parseInt(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s) }
        return nil
    }

    private static func parseInt64(_ v: Any?) -> Int64? {
        if let i = v as? Int64 { return i }
        if let i = v as? Int { return Int64(i) }
        if let d = v as? Double { return Int64(d) }
        if let s = v as? String { return Int64(s) }
        return nil
    }

    private static func parseDouble(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        return nil
    }

    private static func parseFPS(_ v: Any?) -> Double? {
        if let d = parseDouble(v) { return d }
        guard let s = nonEmptyString(v), s.contains("/") else { return nil }
        let parts = s.split(separator: "/").compactMap { Double($0) }
        guard parts.count == 2, parts[1] > 0 else { return nil }
        return parts[0] / parts[1]
    }

    private static func parseCodecs(_ raw: String?) -> (String, String) {
        guard let raw, !raw.isEmpty else { return ("h264", "aac") }
        let parts = raw.split(separator: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let v = parts.first.flatMap { $0.isEmpty ? nil : $0 } ?? "h264"
        let a = parts.count > 1 && !parts[1].isEmpty ? parts[1] : "aac"
        return (v, a)
    }

    // 回调：成功给 data + 最终地址；失败给错误串
    private static func request(_ urlString: String, referer: String,
                                session: URLSession,
                                done: @escaping (Data?, String?, String?) -> Void) {
        guard let u = URL(string: urlString) else { done(nil, nil, "链接无效"); return }
        var req = URLRequest(url: u)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        session.dataTask(with: req) { data, resp, err in
            if let err { done(nil, nil, err.localizedDescription); return }
            let http = resp as? HTTPURLResponse
            let finalURL = http?.url?.absoluteString ?? urlString
            if let code = http?.statusCode, code >= 400 {
                let stage = u.host == "mod-api.xinpianchang.com" ? "媒体服务" : "作品页"
                done(nil, finalURL, "\(stage)返回 HTTP \(code)"); return
            }
            guard let data else { done(nil, finalURL, "无响应数据"); return }
            done(data, finalURL, nil)
        }.resume()
    }
}
