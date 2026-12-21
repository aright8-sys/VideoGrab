import Foundation

enum ExportMode: String, Codable, CaseIterable, Identifiable {
    case off = "关闭"
    case sidecar = "单独保存"
    case embed = "嵌入视频"
    var id: String { rawValue }
}
struct MediaOptions: Codable, Equatable {
    var subtitles = ExportMode.off
    var languages = "zh.*,en.*"
    var cover = ExportMode.off
    var comments = ExportMode.off
    var clip = false
    var start = 0.0
    var end = 30.0
    var precise = false
    var active: Bool { subtitles != .off || cover != .off || comments != .off || clip }
    var valid: Bool {
        (!clip || (start >= 0 && end > start && end.isFinite))
            && (subtitles == .off
                || languages.range(
                    of: #"^[A-Za-z0-9-]+(?:\.\*)?(?:,[A-Za-z0-9-]+(?:\.\*)?)*$"#, options: .regularExpression)
                    != nil)
    }
    var arguments: [String] {
        var args: [String] = []
        if subtitles != .off {
            args += [
                "--write-subs", "--write-auto-subs", "--sub-langs", languages, "--sub-format",
                "srt/vtt/best",
                "--convert-subs", "srt",
            ]
            if subtitles == .embed { args.append("--embed-subs") }
        }
        if cover != .off {
            args += ["--write-thumbnail", "--convert-thumbnails", "jpg"]
            if cover == .embed { args.append("--embed-thumbnail") }
        }
        return args
    }
}

final class BulletScreen: NSObject, XMLParserDelegate {
    private var fields = [String]()
    private var text = ""
    private var events = [(Double, Int, Int, String)]()
    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String]
    ) {
        guard elementName == "d" else { return }
        fields = (attributeDict["p"] ?? "").components(separatedBy: ",")
        text = ""
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if !fields.isEmpty { text += string }
    }
    func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        defer { fields = [] }
        guard elementName == "d", fields.count >= 4, let t = Double(fields[0]), t.isFinite, t >= 0,
            t < 1e7,
            let mode = Int(fields[1]), (1...6).contains(mode), let color = Int(fields[3]), !text.isEmpty
        else { return }
        let safe = String(text.prefix(100)).replacingOccurrences(of: "\\", with: "＼")
            .replacingOccurrences(of: "{", with: "｛").replacingOccurrences(of: "}", with: "｝")
            .components(separatedBy: .newlines).joined(separator: " ")
        events.append((t, mode, color, safe))
    }
    static func time(_ s: Double) -> String {
        let t = Int((s * 100).rounded())
        return String(format: "%d:%02d:%02d.%02d", t / 360000, t / 6000 % 60, t / 100 % 60, t % 100)
    }
    func ass(_ xml: Data, clip: Range<Double>? = nil) throws -> String {
        let parser = XMLParser(data: xml)
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        guard parser.parse(), !events.isEmpty else { throw MediaError("未获取到可用弹幕，已保留视频。") }
        var result = """
            [Script Info]
            ScriptType: v4.00+
            PlayResX: 1920
            PlayResY: 1080
            WrapStyle: 2
            [V4+ Styles]
            Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
            Style: Default,PingFang SC,40,&H00FFFFFF,&H00FFFFFF,&H00000000,&H60000000,0,0,0,0,100,100,0,0,1,2,0,8,0,0,0,1
            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

            """
        var available = [Double](repeating: 0, count: 19)
        for (t, mode, rgb, s) in events.sorted(by: { $0.0 < $1.0 }) {
            let fixed = mode == 4 || mode == 5
            let range =
                mode == 4 ? Array((16..<19).reversed()) : (mode == 5 ? Array(0..<3) : Array(3..<16))
            guard let lane = range.first(where: { available[$0] <= t }) else { continue }
            let y = 14 + lane * 49
            let margin = 35 + s.utf16.count * 22
            let duration = fixed ? 4.0 : Double(1920 + margin * 2) / 320
            available[lane] = t + (fixed || mode == 6 ? duration : Double(margin * 2 + 40) / 320)
            let x = mode == 6 ? -margin : 1920 + margin
            let start = max(t, clip?.lowerBound ?? 0)
            let end = min(t + duration, clip?.upperBound ?? (t + duration))
            guard start < end else { continue }
            let origin = clip?.lowerBound ?? 0
            func position(_ moment: Double) -> Int {
                Int((Double(x) + Double(1920 - 2 * x) * (moment - t) / duration).rounded())
            }
            let motion =
                fixed ? "\\pos(960,\(y))" : "\\move(\(position(start)),\(y),\(position(end)),\(y))"
            let bgr = ((rgb & 255) << 16) | (rgb & 0xff00) | ((rgb >> 16) & 255)
            result +=
                "Dialogue: 0,\(Self.time(start-origin)),\(Self.time(end-origin)),Default,,0,0,0,,{\(motion)\\c&H\(String(format:"%06X",bgr))&}\(s)\n"
        }
        return result
    }
    static func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 32 * 1024 * 1024 else {
            throw MediaError("无法获取弹幕，请检查网络。")
        }
        return data
    }
    static func load(_ source: URL, clip: Range<Double>? = nil) async throws -> String {
        var page = source
        if Sites.matches(source.host ?? "", ["b23.tv"]) {
            let (_, response) = try await URLSession.shared.data(from: source)
            if let resolved = response.url { page = resolved }
        }
        guard Sites.isBilibili(page.host ?? ""),
            let range = page.path.range(of: #"BV[a-zA-Z0-9]+|av[0-9]+"#, options: .regularExpression)
        else {
            throw MediaError("请使用哔哩哔哩视频链接获取弹幕。")
        }
        let id = String(page.path[range])
        let query = id.hasPrefix("av") ? "aid=" + String(id.dropFirst(2)) : "bvid=" + id
        let raw = try await fetch(
            URL(string: "https://api.bilibili.com/x/web-interface/view?" + query)!)
        let n =
            Int(
                URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first(where: {
                    $0.name == "p"
                })?.value ?? "1") ?? 1
        guard let json = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
            let info = json["data"] as? [String: Any], let pages = info["pages"] as? [[String: Any]],
            n > 0, n <= pages.count, let cid = pages[n - 1]["cid"] as? Int
        else { throw MediaError("找不到该分集的弹幕。") }
        let xml = try await fetch(URL(string: "https://comment.bilibili.com/\(cid).xml")!)
        return try BulletScreen().ass(xml, clip: clip)
    }
}
struct MediaError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
