import Foundation

@MainActor final class MediaExport {
    private var process: Process?
    func cancel() {
        if process?.isRunning == true { process?.terminate() }
        process = nil
    }

    private func run(_ tool: String, _ args: [String], cwd: URL, inspect: Bool = false) async throws
        -> String
    {
        try Task.checkCancellation()
        let p = Process()
        let pipe = Pipe()
        p.currentDirectoryURL = cwd
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
        p.arguments = ["-n", "10", tool, "-nostdin", "-hide_banner", "-nostats"] + args
        p.standardError = pipe
        p.standardOutput = FileHandle.nullDevice
        process = p
        try p.run()
        let result = await Task.detached {
            var output = Data()
            while true {
                let chunk = pipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                if output.count < 65536 { output.append(chunk) }
            }
            p.waitUntilExit()
            return String(decoding: output, as: UTF8.self)
        }.value
        try Task.checkCancellation()
        if process === p { process = nil }
        guard inspect || p.terminationStatus == 0 else {
            throw MediaError("视频处理失败，已保留原文件。请检查磁盘空间或改用外挂弹幕。")
        }
        return result
    }

    static func isHDR(_ text: String) -> Bool {
        ["smpte2084", "arib-std-b67", "dolby vision", "dovi", "dvh1", "dvhe", "bt2020"].contains {
            text.lowercased().contains($0)
        }
    }

    func export(file: URL, job: PendingJob, tool: String, notice: @escaping (String) -> Void)
        async throws -> String
    {
        let options = job.media
        let base = file.deletingPathExtension()
        let dir = file.deletingLastPathComponent()
        guard options.valid else { throw MediaError("请检查剪辑时间和字幕设置。") }
        let scan =
            (options.comments == .embed || options.clip)
            ? try await run(tool, ["-i", file.path], cwd: dir, inspect: true) : ""
        let hdr = Self.isHDR(scan) || job.format?.isHDR == true
        let clip = options.clip ? options.start..<options.end : nil
        let burn =
            options.comments == .embed && !hdr && Sites.isBilibili(URL(string: job.link)?.host ?? "")
        let encode = burn || (options.precise && options.clip && !hdr)
        var ass: String?
        var sidecars: [(String, String)] = []
        if hdr && options.precise && options.clip {
            notice("已改用快速剪辑以保留 HDR，剪辑点可能略有偏差。")
        }
        if options.comments != .off, let url = URL(string: job.link), Sites.isBilibili(url.host ?? "") {
            // FFmpeg's output seek evaluates the burn-in filter on the original timeline.
            ass = try await BulletScreen.load(url, clip: burn ? nil : clip)
            try Task.checkCancellation()
            if !burn, let ass {
                if options.comments == .embed {
                    notice(options.clip && options.precise ? "HDR 已使用快速剪辑，弹幕单独保存。" : "HDR 视频已保留原色，弹幕单独保存。")
                }
                sidecars.append((".danmaku.ass", ass))
            }
        }
        func saveSidecars(for movie: URL) throws {
            for (suffix, text) in sidecars {
                let name = movie.deletingPathExtension().lastPathComponent + suffix
                try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
        }
        guard options.clip || burn else {
            try saveSidecars(for: file)
            return file.lastPathComponent
        }
        sidecars += try ClipCaptions.sidecars(for: file, options: options)
        let stem = ".vg-" + UUID().uuidString
        let tmp = dir.appendingPathComponent(stem + ".mp4")
        let sub = dir.appendingPathComponent(stem + ".ass")
        var cleanup = [tmp, sub]
        defer { for url in cleanup { try? FileManager.default.removeItem(at: url) } }

        // A seek into a mov_text packet drops the first cue, and -t cannot trim its end.
        // Extract text tracks before cutting, then mux the rebased cues into the finished clip.
        var captions: [(url: URL, language: String)] = []
        if options.clip {
            let streams = scan.split(separator: "\n").filter {
                $0.contains("Stream #0:") && $0.contains("Subtitle:")
            }
            for (index, line) in streams.enumerated() {
                let url = dir.appendingPathComponent("\(stem)-\(index).srt")
                cleanup.append(url)
                _ = try await run(
                    tool, ["-y", "-i", file.path, "-map", "0:s:\(index)", "-c:s", "srt", url.path], cwd: dir)
                let input = try String(contentsOf: url, encoding: .utf8)
                let output = ClipCaptions.srt(input, start: options.start, end: options.end)
                guard !output.isEmpty else { continue }
                try output.write(to: url, atomically: true, encoding: .utf8)
                let language =
                    line.firstMatch(of: #/\(([a-z]{3})\): Subtitle:/#).map { String($0.1) } ?? "und"
                captions.append((url, language))
            }
        }
        var args = ["-y"]
        let seek = ["-ss", String(options.start)]
        if options.clip && !encode { args += seek }
        args += ["-i", file.path]
        if options.clip && encode { args += seek }
        if options.clip { args += ["-t", String(options.end - options.start)] }
        args += ["-map", "0:V:0", "-map", "0:a?"]
        if !options.clip { args += ["-map", "0:s?", "-c:s", "mov_text"] }
        if burn, let ass {
            try ass.write(to: sub, atomically: true, encoding: .utf8)
            args += ["-vf", "ass=\(sub.lastPathComponent)"]
        }
        if encode {
            args += ["-c:v", "libx264", "-preset", "fast", "-crf", "18", "-c:a", "aac", "-b:a", "192k"]
        } else {
            args += ["-c", "copy"]
        }
        if options.cover == .embed {
            args += ["-map", "0:v:1?", "-c:v:1", "copy", "-disposition:v:1", "attached_pic"]
        }
        args += ["-movflags", "+faststart", tmp.path]
        _ = try await run(tool, args, cwd: dir)
        var completed = tmp
        if !captions.isEmpty {
            let mux = dir.appendingPathComponent(stem + "-mux.mp4")
            cleanup.append(mux)
            var join = ["-y", "-i", tmp.path]
            for track in captions { join += ["-i", track.url.path] }
            join += ["-map", "0", "-c", "copy", "-c:s", "mov_text"]
            for (index, track) in captions.enumerated() {
                join += ["-map", "\(index+1):s:0", "-metadata:s:s:\(index)", "language=\(track.language)"]
            }
            join += ["-disposition:s:0", "default", "-movflags", "+faststart", mux.path]
            _ = try await run(tool, join, cwd: dir)
            completed = mux
        }
        let suffix = (options.clip ? " [\(options.start)-\(options.end)s]" : "") + (burn ? " [弹幕]" : "")
        let dest = dir.appendingPathComponent(base.lastPathComponent + suffix + ".mp4")
        guard rename(completed.path, dest.path) == 0 else { throw MediaError("无法写入目标文件，请检查目录权限。") }
        try saveSidecars(for: dest)
        return dest.lastPathComponent
    }
}
