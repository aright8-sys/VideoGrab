import Foundation

/// 编码偏好设置（影响未手动指定单条格式时的默认优先排序）。
enum CodecPreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case compatible
    case compact
    case quality

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compatible: return "兼容优先（H.264）"
        case .compact:    return "体积优先（AV1 / H.265）"
        case .quality:    return "画质优先"
        }
    }

    var shortTitle: String {
        switch self {
        case .compatible: return "兼容 H.264"
        case .compact:    return "省体积 AV1/HEVC"
        case .quality:    return "画质优先"
        }
    }

    var ytDlpSortArgs: [String] {
        switch self {
        case .compatible:
            return ["-S", "vcodec:h264,acodec:aac,ext:mp4:m4a"]
        case .compact:
            return ["-S", "vcodec:av01,vcodec:h265,vcodec:vp9"]
        case .quality:
            return []
        }
    }
}

/// 真实媒体格式条目（从 yt-dlp `--dump-single-json` 解析得到）。
struct MediaFormat: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let ext: String
    let vcodec: String
    let acodec: String
    let width: Int?
    let height: Int?
    let fps: Double?
    let tbrKbps: Double?
    let filesizeBytes: Int64?
    let dynamicRange: String?
    let formatNote: String?
    let isAudioOnly: Bool
    let isVideoOnly: Bool

    var isHDR: Bool {
        let dr = (dynamicRange ?? "").uppercased()
        if dr.contains("HDR") || dr.contains("HLG") || dr.contains("PQ") || dr.contains("DOLBY") {
            return true
        }
        let note = (formatNote ?? "").uppercased()
        let codec = vcodec.lowercased()
        return dr == "DV" || note.contains("HDR") || note.contains("DOLBY VISION")
            || note.contains("杜比视界") || codec.hasPrefix("dvh1") || codec.hasPrefix("dvhe")
    }

    var codecLabel: String {
        let primary = isAudioOnly ? acodec : vcodec
        let lower = primary.lowercased()
        if lower.hasPrefix("avc1") || lower.contains("h264") { return "H.264" }
        if lower.hasPrefix("hev1") || lower.hasPrefix("hvc1") || lower.contains("h265") || lower.contains("hevc") { return "H.265" }
        if lower.hasPrefix("av01") || lower.contains("av1") { return "AV1" }
        if lower.hasPrefix("vp9") || lower.hasPrefix("vp09") { return "VP9" }
        if lower.hasPrefix("mp4a") || lower.contains("aac") { return "AAC" }
        if lower.contains("opus") { return "Opus" }
        if lower.contains("flac") { return "FLAC" }
        if lower.contains("mp3") { return "MP3" }
        return primary == "none" || primary.isEmpty ? ext.uppercased() : primary
    }

    var resolutionLabel: String {
        if isAudioOnly { return "纯音频" }
        if let h = height, h > 0 {
            if let fps, fps >= 50 {
                return "\(h)p\(Int(fps.rounded()))"
            }
            return "\(h)p"
        }
        if let note = formatNote, !note.isEmpty { return note }
        return ext.uppercased()
    }

    var sizeLabel: String {
        guard let bytes = filesizeBytes, bytes > 0 else { return "未知大小" }
        let mb = Double(bytes) / 1_048_576
        if mb >= 1024 {
            return String(format: "%.2f GB", mb / 1024)
        }
        return String(format: "%.1f MB", mb)
    }

    var summaryLine: String {
        var parts = [resolutionLabel, codecLabel]
        if isHDR { parts.append("HDR") }
        if let tbrKbps, tbrKbps > 0 {
            parts.append("\(Int(tbrKbps.rounded())) kbps")
        }
        parts.append(sizeLabel)
        if isVideoOnly { parts.append("自动混音") }
        return parts.joined(separator: " · ")
    }
}

/// 合集 / 播放列表条目。
struct PlaylistEntry: Identifiable, Equatable, Sendable {
    let id: String
    let index: Int
    let title: String
    let url: String
    let durationSec: Double?
    let thumbnailURL: String?

    var durationLabel: String? {
        guard let durationSec, durationSec > 0 else { return nil }
        let total = Int(durationSec.rounded())
        let m = total / 60
        let s = total % 60
        if m >= 60 {
            return String(format: "%d:%02d:%02d", m / 60, m % 60, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

/// 探测结果：既可表示单视频的真实格式列表，也可表示合集/播放列表的分集列表。
struct MediaProbeResult: Equatable, Sendable {
    let title: String
    let uploader: String?
    let durationSec: Double?
    let thumbnailURL: String?
    let formats: [MediaFormat]
    let entries: [PlaylistEntry]
}

enum PlaylistDetector {
    /// 判断 URL 是否大概率是合集、播放列表、UP 主主页或收藏夹。
    static func looksLikeCollection(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()
        let query = (url.query ?? "").lowercased()

        if Sites.isBilibili(host) {
            return path.contains("/list/")
                || host.hasPrefix("space.")
                || path.contains("favlist")
                || query.contains("season_id=")
                || query.contains("collection")
        }
        if Sites.isYouTube(host) {
            return path.contains("/playlist")
                || query.contains("list=")
                || path.hasPrefix("/@")
                || path.contains("/channel/")
                || path.hasPrefix("/c/")
                || path.hasSuffix("/videos")
        }
        return path.contains("/playlist") || query.contains("list=")
    }
}

enum MediaFormatParser {
    /// 解析 yt-dlp `--dump-single-json` 输出。
    static func parseProbeJSON(_ data: Data, fallbackBaseURL: URL? = nil) -> MediaProbeResult? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        let title = (root["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let uploader = (root["uploader"] as? String) ?? (root["channel"] as? String)
        let durationSec = parseDouble(root["duration"])
        let thumbnailURL = root["thumbnail"] as? String

        var parsedEntries: [PlaylistEntry] = []
        if let rawEntries = root["entries"] as? [[String: Any]] {
            for (idx, item) in rawEntries.enumerated() {
                let entryID = (item["id"] as? String) ?? "\(idx + 1)"
                let entryTitle = ((item["title"] as? String) ?? "第 \(idx + 1) 集")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedURL = resolveEntryURL(item, fallbackBaseURL: fallbackBaseURL)
                guard !resolvedURL.isEmpty else { continue }
                let entryDuration = parseDouble(item["duration"])
                let entryThumb = item["thumbnail"] as? String
                parsedEntries.append(PlaylistEntry(
                    id: "\(entryID)#\(idx)",
                    index: idx + 1,
                    title: entryTitle.isEmpty ? "第 \(idx + 1) 集" : entryTitle,
                    url: resolvedURL,
                    durationSec: entryDuration,
                    thumbnailURL: entryThumb
                ))
            }
        }

        var parsedFormats: [MediaFormat] = []
        if let rawFormats = root["formats"] as? [[String: Any]] {
            for fmt in rawFormats {
                guard let id = fmt["format_id"] as? String, !id.isEmpty else { continue }
                let ext = ((fmt["ext"] as? String) ?? "mp4").lowercased()
                let vcodec = ((fmt["vcodec"] as? String) ?? "none")
                let acodec = ((fmt["acodec"] as? String) ?? "none")
                let note = fmt["format_note"] as? String

                // 过滤缩略图雪碧图（storyboard / mhtml）及完全无音视频流条目
                if ext == "mhtml" || (note?.lowercased().contains("storyboard") == true) {
                    continue
                }
                if vcodec == "none" && acodec == "none" {
                    continue
                }

                let width = parseInt(fmt["width"])
                let height = parseInt(fmt["height"])
                let fps = parseDouble(fmt["fps"])
                let tbr = parseDouble(fmt["tbr"])
                let filesize = parseInt64(fmt["filesize"]) ?? parseInt64(fmt["filesize_approx"])
                let dr = fmt["dynamic_range"] as? String

                let isAudioOnly = (vcodec == "none") && (acodec != "none")
                let isVideoOnly = (vcodec != "none") && (acodec == "none")

                parsedFormats.append(MediaFormat(
                    id: id,
                    ext: ext,
                    vcodec: vcodec,
                    acodec: acodec,
                    width: width,
                    height: height,
                    fps: fps,
                    tbrKbps: tbr,
                    filesizeBytes: filesize,
                    dynamicRange: dr,
                    formatNote: note,
                    isAudioOnly: isAudioOnly,
                    isVideoOnly: isVideoOnly
                ))
            }
        }

        // 排序：视频流按分辨率/帧率/码率降序，纯音频放最后
        parsedFormats.sort { lhs, rhs in
            if lhs.isAudioOnly != rhs.isAudioOnly {
                return !lhs.isAudioOnly
            }
            let lh = lhs.height ?? 0
            let rh = rhs.height ?? 0
            if lh != rh { return lh > rh }
            let lf = lhs.fps ?? 0
            let rf = rhs.fps ?? 0
            if lf != rf { return lf > rf }
            return (lhs.tbrKbps ?? 0) > (rhs.tbrKbps ?? 0)
        }

        return MediaProbeResult(
            title: (title?.isEmpty == false ? title! : nil) ?? "未命名媒体",
            uploader: uploader,
            durationSec: durationSec,
            thumbnailURL: thumbnailURL,
            formats: parsedFormats,
            entries: parsedEntries
        )
    }

    /// 构造传给 yt-dlp 的格式与编码排序参数。
    static func ytDlpFormatArgs(quality: Quality,
                                codecPreference: CodecPreference,
                                selectedFormat: MediaFormat?) -> [String] {
        if let selectedFormat {
            if selectedFormat.isAudioOnly {
                return ["-f", selectedFormat.id]
            }
            if selectedFormat.isVideoOnly {
                return ["-f", "\(selectedFormat.id)+ba/b", "--merge-output-format", "mp4"]
            }
            return ["-f", selectedFormat.id, "--merge-output-format", "mp4"]
        }
        if quality == .audio {
            return quality.formatArgs
        }
        return quality.formatArgs + codecPreference.ytDlpSortArgs
    }

    /// 保证同一视频在不同清晰度 / 音视频模式下的输出文件名互不覆盖。
    static func outputTemplate(saveDir: URL,
                               quality: Quality,
                               selectedFormat: MediaFormat?) -> String {
        let filenameTemplate: String
        if let selectedFormat {
            if selectedFormat.isAudioOnly {
                filenameTemplate = "%(title)s [audio-\(selectedFormat.id)].%(ext)s"
            } else if let h = selectedFormat.height, h > 0 {
                filenameTemplate = "%(title)s [\(h)p-\(selectedFormat.id)].%(ext)s"
            } else {
                filenameTemplate = "%(title)s [\(selectedFormat.id)].%(ext)s"
            }
        } else if quality == .audio {
            filenameTemplate = "%(title)s [audio].%(ext)s"
        } else {
            filenameTemplate = "%(title)s [%(height)sp].%(ext)s"
        }
        return saveDir.appendingPathComponent(filenameTemplate).path
    }

    /// 直链下载时的画质标签，保证同视频不同档位不相互覆盖。
    static func directQualityTag(quality: Quality, selectedFormat: MediaFormat?) -> String {
        if let selectedFormat {
            if selectedFormat.isAudioOnly { return "audio" }
            if let h = selectedFormat.height, h > 0 { return "\(h)p" }
            return selectedFormat.id
        }
        switch quality {
        case .best:  return "best"
        case .p1080: return "1080p"
        case .p720:  return "720p"
        case .audio: return "audio"
        }
    }

    // MARK: - 内部解析辅助

    private static func resolveEntryURL(_ item: [String: Any], fallbackBaseURL: URL?) -> String {
        if let webpage = item["webpage_url"] as? String, webpage.hasPrefix("http") {
            return webpage
        }
        if let rawURL = item["url"] as? String {
            if rawURL.hasPrefix("http") { return rawURL }
            if let baseHost = fallbackBaseURL?.host?.lowercased() {
                if Sites.isYouTube(baseHost) && !rawURL.contains("/") {
                    return "https://www.youtube.com/watch?v=\(rawURL)"
                }
                if Sites.isBilibili(baseHost) && rawURL.hasPrefix("BV") {
                    return "https://www.bilibili.com/video/\(rawURL)"
                }
            }
        }
        if let id = item["id"] as? String, !id.isEmpty, let baseHost = fallbackBaseURL?.host?.lowercased() {
            if Sites.isYouTube(baseHost) {
                return "https://www.youtube.com/watch?v=\(id)"
            }
            if Sites.isBilibili(baseHost), id.hasPrefix("BV") {
                return "https://www.bilibili.com/video/\(id)"
            }
        }
        return ""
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
}
