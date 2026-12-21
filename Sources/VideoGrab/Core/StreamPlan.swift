import Foundation

struct StreamPlan {
    let filename: String
    let streams: [EngineRequest]

    // The HTML player often omits DASH or only advertises the guest rendition.
    // Use the site's own playback metadata for this part and the current login.
    static func playerInfo(page: URL, login: LoginRecord?) async -> String {
        guard Sites.isBilibili(page.host ?? ""), page.scheme == "https" else { return "" }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        for c in login?.cookies ?? [] { session.configuration.httpCookieStorage?.setCookie(c) }
        func read(_ url: URL) async throws -> (Data, URL) {
            var request = URLRequest(url: url, timeoutInterval: 5)
            request.setValue(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/18.0 Safari/605.1.15",
                forHTTPHeaderField: "User-Agent")
            request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, let target = response.url,
                Sites.isBilibili(target.host ?? ""), data.count < 8 << 20
            else { throw URLError(.badServerResponse) }
            return (data, target)
        }
        do {
            let source = Sites.matches(page.host ?? "", ["b23.tv"]) ? try await read(page).1 : page
            guard let match = source.path.firstMatch(of: #/\/video\/(BV[a-zA-Z0-9]+|av[0-9]+)/#) else {
                return String(decoding: try await read(source).0, as: UTF8.self)
            }
            let id = String(match.1)
            let query = id.hasPrefix("av") ? "aid=" + String(id.dropFirst(2)) : "bvid=" + id
            let part =
                Int(
                    URLComponents(url: source, resolvingAgainstBaseURL: false)?.queryItems?.first(where: {
                        $0.name == "p"
                    })?.value ?? "1") ?? 1
            let api = "https://api.bilibili.com/x/"
            let view = try await read(URL(string: api + "web-interface/view?" + query)!).0
            guard let result = try JSONSerialization.jsonObject(with: view) as? [String: Any],
                let data = result["data"] as? [String: Any], let pages = data["pages"] as? [[String: Any]],
                part > 0, part <= pages.count, let cid = pages[part - 1]["cid"] as? Int
            else { return "" }
            let path = "player/playurl?\(query)&cid=\(cid)&fnver=0&fnval=4048&fourk=1"
            let resultData = try await read(URL(string: api + path)!).0
            return String(decoding: resultData, as: UTF8.self)
        } catch { return "" }
    }

    // Only race mirrors advertised by the player for this exact track.
    static func mirrors(of url: URL, page: String) -> [String] {
        guard !url.path.isEmpty, url.pathExtension == "m4s" else { return [] }
        let normalized = page.replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\u0026", with: "&")
        let re = try? NSRegularExpression(pattern: #"https://[^"\s<>\\]+"#)
        var seen = Set([url.absoluteString])
        let hits = re?.matches(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) ?? []
        return Array(
            hits.compactMap { m -> String? in
                let raw = (normalized as NSString).substring(with: m.range)
                guard let other = URL(string: raw), other.path == url.path,
                    Sites.matches(other.host ?? "", ["bilivideo.com", "bilivideo.cn"]), seen.insert(raw).inserted
                else { return nil }
                return raw
            }.prefix(5))
    }

    init?(info: Data, directory: URL, tag: String, page: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: info) as? [String: Any],
            let title = obj["title"] as? String, let tracks = obj["requested_formats"] as? [[String: Any]],
            tracks.count == 2, tracks[0]["acodec"] as? String == "none",
            tracks[1]["vcodec"] as? String == "none"
        else { return nil }
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/:\\\n\r")).joined(separator: "_")
        let resolution = tracks[0]["height"] as? Int
        let file = String(safe.prefix(65)) + " [\(resolution.map { "\($0)p" } ?? "video")-\(tag)].mp4"
        guard !file.contains("/") else { return nil }
        var items: [EngineRequest] = []
        for (i, track) in tracks.enumerated() {
            guard let raw = track["url"] as? String, let url = URL(string: raw), url.scheme == "https",
                track["has_drm"] as? Bool != true, track["protocol"] as? String == "https"
            else { return nil }
            var headers = (track["http_headers"] as? [String: String]) ?? [:]
            headers = headers.filter {
                ["referer", "user-agent", "origin", "accept"].contains($0.key.lowercased())
            }
            items.append(
                EngineRequest(
                    URL: raw, Destination: directory.appendingPathComponent(".\(file).\(i).m4s").path,
                    Headers: headers, Alternatives: Self.mirrors(of: url, page: page)))
        }
        streams = items
        filename = file
    }
}

extension Downloader {
    func startTracks(
        _ plan: StreamPlan, in folder: URL, ffmpeg: String, at i: Int = 0,
        onProgress: @escaping (Double?, String?) -> Void,
        onFinish: @escaping (DownloadResult) -> Void
    ) {
        if i < plan.streams.count {
            engine.start(
                plan.streams[i],
                progress: { ratio, msg in
                    onProgress(ratio.map { $0 < 0 ? -1 : (Double(i) + $0) / 2 }, msg)
                },
                finish: { result in
                    if case .failure = result {
                        onFinish(result)
                        return
                    }
                    self.startTracks(
                        plan, in: folder, ffmpeg: ffmpeg, at: i + 1, onProgress: onProgress, onFinish: onFinish)
                })
            return
        }
        let out = folder.appendingPathComponent(plan.filename)
        let tmp = folder.appendingPathComponent(".\(UUID()).mp4")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = [
            "-nostdin", "-i", plan.streams[0].Destination, "-i", plan.streams[1].Destination,
            "-map", "0:v:0", "-map", "1:a:0", "-c", "copy", "-movflags", "+faststart", tmp.path,
        ]
        onProgress(-1, "正在合并音视频…")
        runDownload(p, retryOnForbidden: false, onProgress: { _, _ in }) { result in
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard case .success = result else {
                onFinish(result)
                return
            }
            guard rename(tmp.path, out.path) == 0 else {
                onFinish(.failure("无法保存视频，请检查目录权限。"))
                return
            }
            for track in plan.streams { try? FileManager.default.removeItem(atPath: track.Destination) }
            onFinish(.success(plan.filename))
        }
    }
}
