import Foundation

struct EngineFile: Codable, Identifiable, Equatable {
    let Index: Int
    let Path: String
    let Size: Int64
    var id: Int { Index }
}

struct EngineRequest: Encodable {
    let ID = UUID().uuidString
    var Method = "task.start"
    var URL: String
    var Destination: String
    var Proxy = ""
    var Headers: [String: String] = [:]
    var FFmpeg = ""
    var Audio = false
    var Alternatives: [String] = []
    var Files: [Int] = []
}

struct EngineEvent: Decodable {
    let ID, Event, Message: String
    let Bytes, Total, Speed: Int64
    let Files: [EngineFile]?
}

@MainActor final class EngineClient {
    private let executable: URL?
    init(executable: URL? = nil) { self.executable = executable }
    private var process: Process?
    private var input: Pipe?
    // 取消通过关闭标准输入通知引擎。关闭与写入必须串行，避免写入已关闭的 FileHandle。
    private let inputQueue = DispatchQueue(label: "com.local.VideoGrab.engine.input", qos: .userInitiated)
    static var binary: URL? {
        let paths = [
            Bundle.main.resourceURL?.appendingPathComponent("bin/vg-engine"),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("vg-engine"),
        ]
        return paths.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func cancel() {
        if let input {
            inputQueue.async { try? input.fileHandleForWriting.close() }
        }
        input = nil
        process = nil
    }

    func start(
        _ request: EngineRequest, retries: Int = 1,
        files: @escaping ([EngineFile]) -> Void = { _ in },
        progress: @escaping (Double?, String?) -> Void, finish: @escaping (DownloadResult) -> Void
    ) {
        cancel()
        guard let binary = executable ?? Self.binary else {
            finish(.failure("缺少下载引擎，请重新安装 VideoGrab。"))
            return
        }
        let proc = Process()
        let pipe = Pipe()
        let stdin = Pipe()
        proc.executableURL = binary
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = stdin
        do {
            let data = try JSONEncoder().encode(request) + Data([10])
            guard data.count < 1 << 20 else {
                finish(.failure("任务过大，请分批选择。"))
                return
            }
            try proc.run()
            input = stdin
            process = proc
            inputQueue.async {
                try? stdin.fileHandleForWriting.write(contentsOf: data)
            }
        } catch {
            finish(.failure("无法启动下载引擎，请检查安装包。"))
            return
        }
        Task { [weak self] in
            var result: DownloadResult?
            do {
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    guard self?.process === proc else { return }
                    guard let e = try? JSONDecoder().decode(EngineEvent.self, from: Data(line.utf8)),
                        e.ID == request.ID
                    else { continue }
                    switch e.Event {
                    case "task.progress":
                        let ratio = e.Total > 0 ? min(Double(e.Bytes) / Double(e.Total), 1) : -1
                        progress(
                            ratio,
                            String(format: "已下载 %.1f MB · %.1f MB/s", Double(e.Bytes) / 1e6, Double(e.Speed) / 1e6))
                    case "task.failed": result = .failure(e.Message)
                    case "task.done": result = .success(e.Message)
                    case "torrent.files": files(e.Files ?? [])
                    default: break
                    }
                }
            } catch { result = .failure("引擎连接中断，请重试。") }
            guard let self, self.process === proc else { return }
            self.cancel()
            if let result {
                finish(result)
            } else if retries > 0 {
                progress(nil, "引擎已重启，正在校验分段…")
                self.start(request, retries: retries - 1, files: files, progress: progress, finish: finish)
            } else {
                finish(.failure("引擎意外退出。已保留下载分段，请重试。"))
            }
        }
    }
}
