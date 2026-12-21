import Foundation

/// Retain cues crossing either cut, rebasing the surviving interval to the new file.
enum ClipCaptions {
    static func srt(_ text: String, start: Double, end: Double) -> String {
        func seconds(_ time: Substring) -> Double? {
            let fields = time.replacingOccurrences(of: ",", with: ".").split(separator: ":")
            guard fields.count == 3, let h = Double(fields[0]), let m = Double(fields[1]),
                let s = Double(fields[2])
            else { return nil }
            let total = h * 3600 + m * 60 + s
            return total.isFinite ? total : nil
        }
        func stamp(_ seconds: Double) -> String {
            let n = Int((seconds * 1000).rounded())
            return String(
                format: "%02d:%02d:%02d,%03d", n / 3_600_000, n / 60000 % 60, n / 1000 % 60, n % 1000)
        }
        var result = ""
        var index = 1
        for block in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n")
            guard let i = lines.firstIndex(where: { $0.contains("-->") }), i + 1 < lines.count else {
                continue
            }
            let times = lines[i].split(whereSeparator: \.isWhitespace)
            guard times.count >= 3, let a = seconds(times[0]), let b = seconds(times[2]) else { continue }
            let lo = max(start, a)
            let hi = min(end, b)
            guard hi > lo, hi - start < 1e8 else { continue }
            result += "\(index)\n\(stamp(lo-start)) --> \(stamp(hi-start))\n"
            result += lines[(i + 1)...].joined(separator: "\n") + "\n\n"
            index += 1
        }
        return result
    }

    // Match only subtitle sidecars with the same stem and a language suffix requested in this job.
    static func sidecars(for file: URL, options: MediaOptions) throws -> [(String, String)] {
        guard options.subtitles == .sidecar else { return [] }
        let stem = file.deletingPathExtension().lastPathComponent
        let files = try FileManager.default.contentsOfDirectory(
            at: file.deletingLastPathComponent(),
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        return try files.compactMap { url in
            let name = url.lastPathComponent
            guard name.hasPrefix(stem + "."), name.hasSuffix(".srt") else { return nil }
            let suffix = String(name.dropFirst(stem.count))
            let lang = String(suffix.dropFirst().dropLast(4))
            guard
                suffix == ".srt"
                    || options.languages.split(separator: ",").contains(where: {
                        $0 == "all" || ($0.hasSuffix(".*") ? lang.hasPrefix($0.dropLast(2)) : lang == $0)
                    })
            else { return nil }
            let info = try url.resourceValues(forKeys: [
                .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
            ])
            guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) < 32 << 20
            else { return nil }
            let text = try String(contentsOf: url, encoding: .utf8)
            let output = options.clip ? srt(text, start: options.start, end: options.end) : text
            return output.isEmpty ? nil : (suffix, output)
        }
    }
}
