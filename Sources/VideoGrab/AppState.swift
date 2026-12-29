import SwiftUI
import AppKit

struct LinkLine: Identifiable, Equatable {
    let id: UUID
    var text: String
    init(id: UUID = UUID(), text: String) {
        self.id = id
        self.text = text
    }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var linkLines: [LinkLine] = []
    var urlText: String { linkLines.map(\.text).joined(separator: "\n") }

    @Published var quality: Quality = Quality(rawValue:UserDefaults.standard.string(forKey:"VideoGrab.quality") ?? "") ?? .best {
        didSet { if !isDownloading && running.isEmpty { UserDefaults.standard.set(quality.rawValue,forKey:"VideoGrab.quality") } }
    }
    private var history: HistoryStore?
    func reveal(_ item:RecentDownload) {
        if FileManager.default.fileExists(atPath:item.local.path) {
            NSWorkspace.shared.activateFileViewerSelecting([item.local])
        } else { NSWorkspace.shared.open(item.saveDir) }
    }
    func removeRecord(_ item:RecentDownload) {
        do {
            try history?.remove(item.id)
            recentDownloads.removeAll { $0.id == item.id }
            if lastFinishedItem?.id == item.id { lastFinishedItem = nil }
        } catch { storageError = "无法移除历史记录" }
    }
    func reuse(_ item:RecentDownload) {
        if item.platform == "BT" {
            torrentInput = item.url
            MainWindowController.shared.show(tab:.torrent)
        } else {
            replaceURLText(item.url)
            MainWindowController.shared.show(tab:.downloads)
        }
    }
    @Published var codecPreference: CodecPreference {
        didSet { UserDefaults.standard.set(codecPreference.rawValue, forKey: codecPrefKey) }
    }
    @Published var saveDir: URL

    @Published var isDownloading = false
    @Published var progress: Double = 0
    @Published var statusLine: String = ""
    @Published var downloadSpeed: String = ""
    @Published var lastError: String = ""
    @Published var lastClassifiedError: ClassifiedError?
    @Published var errorActionStatus: String = ""
    @Published var errorActionFailed: Bool = false
    @Published var lastFinishedItem: RecentDownload?
    @Published var lastActiveURL: String = ""
    @Published var clipboardToast: String?
    @Published var recentDownloads: [RecentDownload] = []

    @Published var isProbing = false
    @Published var probeError: String = ""
    @Published var probedMedia: MediaProbeResult?
    @Published var probedURL: String = ""
    @Published var selectedFormatID: String?
    @Published var playlistTitle: String = ""
    @Published var playlistEntries: [PlaylistEntry] = []
    @Published var selectedPlaylistIDs: Set<String> = []
    @Published var galleryPost: GalleryPost?
    @Published var selectedGalleryIDs: Set<String> = []

    @Published var updatingCore = false
    @Published var coreVersion: String = ""
    @Published var denoStatus: String = ""
    @Published var installingDeno = false

    @Published var checkingUpdate = false
    @Published var updateMessage = ""
    @Published var updateIsError = false
    @Published var updateFlow: UpdateFlow = .idle
    private var pendingRelease: UpdateChecker.Release?

    private let clipWatchKey = "VideoGrab.clipboardWatch"
    @Published var clipboardWatchEnabled: Bool

    private let downloader = Downloader()
    private let exporter = MediaExport()
    @Published var media = MediaOptions()
    @Published var mediaNotice = ""
    private let saveDirKey = "VideoGrab.saveDir"
    private let codecPrefKey = "VideoGrab.codecPreference"
    private var downloadID = 0
    private var resolveTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?

    @Published var queueTotal = 0
    @Published var queueIndex = 0
    @Published var queueSummary: QueueSummary?
    private var running: [PendingJob] = []
    var currentJob: PendingJob? { running.first }
    @Published private(set) var suspended: [PendingJob] = []
    @Published var storageError = ""
    @Published private(set) var restoringStorage = false
    @Published private(set) var needsStorageRetry = false
    private var store: TaskStore?
    static func resumeTargets(_ text: String, in jobs: [PendingJob]) -> [PendingJob] {
        let paused = jobs.filter { !$0.failed }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return paused }
        let links = Sites.allURLs(in: text)
        guard !links.isEmpty else { return [] }
        let matches = links.compactMap { link in paused.first { $0.link == link } }
        return matches.count == links.count ? matches : []
    }
    var quickResume: Bool {
        !suspended.isEmpty && !Self.resumeTargets(urlText, in: suspended).isEmpty
    }
    var canPause: Bool { isDownloading && !running.isEmpty }

    private func checkpoint() {
        do { try store?.save(running + suspended) }
        catch { storageError = "无法保存任务，请检查磁盘空间和权限。" }
    }
    func pauseDownload() {
        guard canPause else { return }
        suspended.insert(contentsOf: running, at: 0)
        cancelDownload()
        statusLine = "已暂停"
    }
    func resume(_ job: PendingJob? = nil) {
        guard !isDownloading, !isUpdatingApp else { return }
        let items = suspended.filter { job == nil || $0.id == job?.id }
        suspended.removeAll { job == nil || $0.id == job?.id }
        launch(items)
    }
    func forget(_ job: PendingJob) {
        suspended.removeAll { $0.id == job.id }
        checkpoint()
    }
    private func completeJob(failed: Bool) {
        guard !running.isEmpty else { return }
        var job = running.removeFirst()
        if failed {
            job.failed = true
            suspended.removeAll { $0.link == job.link && $0.failed && $0.directory == job.directory }
            suspended.append(job)
        } else {
            linkLines.removeAll { $0.text == job.link }
            suspended.removeAll { $0.link == job.link && $0.failed && $0.quality == job.quality && $0.directory == job.directory }
        }
        checkpoint()
    }
    private var queueSucceeded = 0
    private var queueFailures: [(link: String, message: String)] = []
    private var clearUpdateMsgTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var downloadActivity: NSObjectProtocol?
    private(set) var isAppNapPrevented = false

    private var autoAddedURLs: Set<String> = []
    private var clipChangeCount = -1
    private var clipTimer: Timer?

    init(forTesting: Bool = false) {
        let defaults = UserDefaults.standard
        if let path = defaults.string(forKey: saveDirKey) {
            saveDir = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            saveDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        }
        clipboardWatchEnabled = defaults.object(forKey: clipWatchKey) as? Bool ?? true
        if let rawCodec = defaults.string(forKey: codecPrefKey),
           let pref = CodecPreference(rawValue: rawCodec) {
            codecPreference = pref
        } else {
            codecPreference = .compatible
        }
        if !forTesting {
            restoreStorage()
            readCoreVersion()
            refreshDenoStatus()
            Notify.bootstrap()
            SelfUpdater.cleanupOldBundles()
            if clipboardWatchEnabled { startClipboardWatch() }
        }
    }

    // Keychain may wait for a password. Never block AppKit or overwrite a locked queue.
    func restoreStorage() {
        guard !restoringStorage, !isDownloading, store == nil else { return }
        restoringStorage = true
        needsStorageRetry = false
        storageError = ""
        Task { @MainActor in
            defer { restoringStorage = false }
            do {
                let (pending, recent) = try await Task.detached(priority: .userInitiated) {
                    _ = try Vault.key()
                    return (try TaskStore().load(), try? HistoryStore().load())
                }.value
                store = TaskStore()
                history = HistoryStore()
                suspended = pending
                if linkLines.isEmpty {
                    let failedLinks = pending.filter(\.failed).map(\.link).filter { $0.hasPrefix("http") }
                    if !failedLinks.isEmpty {
                        replaceURLText(failedLinks.joined(separator: "\n"))
                    }
                }
                if let recent { recentDownloads = recent }
                else { storageError = "无法读取历史记录，原文件已保留。" }
                LoginManager.shared.renewIfNeeded()
            } catch {
                needsStorageRetry = true
                if case VaultError.locked = error {
                    storageError = "本机数据未解锁。请允许 VideoGrab 访问钥匙串后重试。"
                } else {
                    storageError = "未能读取上次的队列，已保留原任务文件。"
                }
            }
        }
    }

    var isUpdatingApp: Bool {
        switch updateFlow {
        case .downloading, .installing: return true
        default: return false
        }
    }

    deinit { clipTimer?.invalidate() }

    // MARK: - 链接列表

    var urlBinding: Binding<String> {
        Binding(get: { self.urlText }, set: { self.replaceURLText($0) })
    }

    func replaceURLText(_ text: String) {
        let rows = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var next: [LinkLine] = []
        for (i, row) in rows.enumerated() {
            if i < linkLines.count, linkLines[i].text == row {
                next.append(linkLines[i])
            } else if i < linkLines.count {
                next.append(LinkLine(id: linkLines[i].id, text: row))
            } else {
                next.append(LinkLine(text: row))
            }
        }
        linkLines = next
    }

    func clearLinks() {
        linkLines = []
        errorActionStatus = ""
        errorActionFailed = false
    }

    func lineBinding(_ id: UUID) -> Binding<String> {
        Binding(
            get: { self.linkLines.first(where: { $0.id == id })?.text ?? "" },
            set: { self.updateLine(id: id, to: $0) }
        )
    }

    func updateLine(id: UUID, to newValue: String) {
        guard let idx = linkLines.firstIndex(where: { $0.id == id }) else { return }
        let pieces = newValue
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if pieces.isEmpty {
            linkLines.remove(at: idx)
            return
        }
        linkLines[idx].text = pieces[0]
        if pieces.count > 1 {
            let extras = pieces.dropFirst().map { LinkLine(text: $0) }
            linkLines.insert(contentsOf: extras, at: idx + 1)
        }
    }

    func setClipboardWatch(_ on: Bool) {
        clipboardWatchEnabled = on
        UserDefaults.standard.set(on, forKey: clipWatchKey)
        clipTimer?.invalidate()
        clipTimer = nil
        if on {
            clipChangeCount = -1
            startClipboardWatch()
        }
    }

    private func startClipboardWatch() {
        clipTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollClipboard() }
        }
    }

    private func pollClipboard() {
        let count = NSPasteboard.general.changeCount
        guard count != clipChangeCount else { return }
        clipChangeCount = count
        ingestClipboard()
    }

    func refreshFromClipboard() {
        ingestClipboard()
    }

    private func ingestClipboard() {
        guard clipboardWatchEnabled, !isDownloading, !isUpdatingApp else { return }
        guard let clip = NSPasteboard.general.string(forType: .string) else { return }
        let found = Sites.allURLs(in: clip).filter(Self.hasHost)
        guard !found.isEmpty else { return }
        let existing = Sites.allURLs(in: urlText)
        let fresh = found.filter { !existing.contains($0) && !autoAddedURLs.contains($0) }
        guard !fresh.isEmpty else { return }
        autoAddedURLs.formUnion(fresh)
        linkLines.append(contentsOf: fresh.map { LinkLine(text: $0) })
        showClipboardToast(for: fresh)
    }

    /// 接收拖拽进 HUD 的文本或 URL，提取合法链接并去重加入队列，返回新增条数。
    @discardableResult
    func ingestDroppedText(_ text: String) -> Int {
        let found = Sites.allURLs(in: text).filter(Self.hasHost)
        guard !found.isEmpty else { return 0 }
        let existing = Sites.allURLs(in: urlText)
        let fresh = found.filter { !existing.contains($0) }
        guard !fresh.isEmpty else { return 0 }
        autoAddedURLs.formUnion(fresh)
        linkLines.append(contentsOf: fresh.map { LinkLine(text: $0) })
        showClipboardToast(for: fresh)
        return fresh.count
    }

    private func showClipboardToast(for urls: [String]) {
        guard !urls.isEmpty else { return }
        let msg: String
        if urls.count == 1, let first = urls.first, let host = URL(string: first)?.host {
            let shortHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            msg = "已捕获 \(shortHost)"
        } else {
            msg = "已捕获 \(urls.count) 条链接"
        }
        clipboardToast = msg
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            self?.clipboardToast = nil
        }
    }

    func beginDownloadActivity() {
        guard downloadActivity == nil else { return }
        downloadActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .suddenTerminationDisabled],
            reason: "VideoGrab active download"
        )
        isAppNapPrevented = true
    }

    func endDownloadActivity() {
        if let act = downloadActivity {
            ProcessInfo.processInfo.endActivity(act)
            downloadActivity = nil
        }
        isAppNapPrevented = false
    }

    private func recordRecentDownload(name: String, url: String) {
        let entry = RecentDownload(id: UUID(), name: name, url: url, saveDir: saveDir, date: Date())
        if queueTotal == 0 { lastFinishedItem = entry }
        recentDownloads.insert(entry, at: 0)
        do { try history?.insert(entry) }
        catch { storageError = "文件已保存，未能写入历史记录。" }
        if history != nil { ActivityLog.append("INFO  下载完成") }
    }

    /// 只要能解析出带点的 host，就当作可下载链接（yt-dlp 本身支持大量站点，不再做站点白名单）。
    private static func hasHost(_ s: String) -> Bool {
        guard let url = URL(string: s), let host = url.host, let scheme = url.scheme else { return false }
        guard scheme == "http" || scheme == "https" else { return false }
        return host.contains(".")
    }

    func chooseSaveDir() {
        guard !isDownloading else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = saveDir
        panel.prompt = "选择"
        if panel.runModal() == .OK, let dir = panel.url {
            saveDir = dir
            UserDefaults.standard.set(dir.path, forKey: saveDirKey)
        }
    }

    @Published var torrentInput: String?
    func startTorrent(_ link: String, selection: [Int], title: String, fingerprint: String?) {
        guard !isDownloading, !isUpdatingApp, !selection.isEmpty else { return }
        var job = PendingJob(link:link,quality:quality,codec:codecPreference,directory:saveDir)
        job.torrentFiles = selection
        job.torrentTitle = title
        job.torrentHash = fingerprint
        launch([job])
    }

    func startDownload() {
        guard !isDownloading, !isUpdatingApp else { return }
        let pending = Self.resumeTargets(urlText, in: suspended)
        if !pending.isEmpty {
            let ids = Set(pending.map(\.id))
            suspended.removeAll { ids.contains($0.id) }
            launch(pending)
            return
        }
        if let torrent = TorrentLink.normalize(urlText), !torrent.hasPrefix("http") {
            torrentInput = torrent
            MainWindowController.shared.show(tab:.torrent)
            return
        }
        let links = Sites.allURLs(in: urlText)
        var freshCopy = false
        if links.count == 1, let item = recentDownloads.first(where: { $0.url == links.first }),
           FileManager.default.fileExists(atPath:item.local.path) {
            let alert = NSAlert()
            alert.messageText = "这条链接已经下载过"
            alert.informativeText = item.name
            alert.addButton(withTitle:"在访达中显示")
            alert.addButton(withTitle:"重新下载")
            alert.addButton(withTitle:"取消")
            switch alert.runModal() {
            case .alertFirstButtonReturn: reveal(item); return
            case .alertSecondButtonReturn: freshCopy = true
            default: return
            }
        }
        guard quality == .audio || media.valid else {
            lastError = "请检查片段的起止时间或字幕语言。"
            return
        }
        launch(links.map { PendingJob(link: $0, quality: quality, codec: codecPreference,
                                      directory: saveDir, format: activeSelectedFormat(for: $0), media: quality == .audio ? MediaOptions() : media, freshCopy:freshCopy) })
    }

    private func launch(_ items: [PendingJob]) {
        guard !items.isEmpty else { return }
        guard !restoringStorage, !needsStorageRetry else {
            MainWindowController.shared.show(tab: .downloads)
            return
        }
        running = items
        queueTotal = items.count > 1 ? items.count : 0
        queueIndex = 0
        queueSucceeded = 0
        queueFailures = []
        queueSummary = nil
        checkpoint()
        startNextInQueue()
    }

    private func startNextInQueue() {
        guard let job = running.first else { finishQueue(); return }
        queueIndex += 1
        downloader.media = job.media
        downloader.copyTag = job.freshCopy == true ? String(job.id.uuidString.prefix(6)) : nil
        mediaNotice = ""
        if quality != job.quality { quality = job.quality }
        if codecPreference != job.codec { codecPreference = job.codec }
        saveDir = job.directory
        beginItem(job.link)
    }

    private func finishQueue() {
        isDownloading = false
        progress = 0
        statusLine = ""
        downloadSpeed = ""
        endDownloadActivity()
        let summary = QueueSummary(succeeded: queueSucceeded,
                                   failed: queueFailures.count,
                                   failures: queueFailures.map { "\(URL(string:$0.link)?.host ?? "任务") —— \($0.message)" })
        queueSummary = summary
        Notify.send(title: summary.failed == 0 ? "队列下载成功" : "队列下载完成",
                    body: summary.failed == 0 ? "\(summary.succeeded) 个链接全部下载完成"
                                              : "成功 \(summary.succeeded) 个，失败 \(summary.failed) 个",
                    fileDir: saveDir)
        queueTotal = 0
        running = []
        queueFailures = []
    }

    private func resolveFailure(_ id: Int, _ link: String, _ msg: String) {
        guard id == downloadID else { return }
        let msg = Privacy.clean(msg)
        if store != nil { ActivityLog.append("ERROR  " + DownloadErrorClassifier.classify(msg).category.rawValue) }
        completeJob(failed: true)
        downloadSpeed = ""
        if queueTotal > 0 {
            queueFailures.append((link, msg))
            isDownloading = false
            progress = 0
            startNextInQueue()
        } else {
            isDownloading = false
            progress = 0
            statusLine = ""
            lastError = msg
            lastClassifiedError = DownloadErrorClassifier.classify(msg)
            errorActionStatus = ""
            errorActionFailed = false
            endDownloadActivity()
        }
    }

    private func activeSelectedFormat(for targetURL: String) -> MediaFormat? {
        guard let selectedFormatID, targetURL == probedURL else { return nil }
        return probedMedia?.formats.first { $0.id == selectedFormatID }
    }

    private func beginItem(_ trimmed: String) {
        resolveTask?.cancel()
        resolveTask = nil
        downloadID += 1
        let id = downloadID
        isDownloading = true
        progress = -1
        downloadSpeed = ""
        lastError = ""
        lastClassifiedError = nil
        errorActionStatus = ""
        errorActionFailed = false
        lastFinishedItem = nil
        lastActiveURL = trimmed
        statusLine = "准备中…"
        beginDownloadActivity()

        if let job = currentJob, let images = job.gallery {
            beginGallery(images,title:job.galleryTitle ?? "Photos",source:job.link,id:id)
            return
        }
        if let job = currentJob, let files = job.torrentFiles {
            guard !job.link.hasPrefix("/") || (job.torrentHash != nil && job.torrentHash == TorrentLink.fingerprint(job.link)) else {
                resolveFailure(id,trimmed,"原种子已变更或移动，请重新选择。")
                return
            }
            statusLine = "正在获取种子信息并校验分块…"
            let folder = "BT-" + String(job.id.uuidString.prefix(8))
            let request = EngineRequest(Method:"torrent.start",URL:job.link,
                Destination:job.directory.appendingPathComponent(folder).path,Files:files)
            downloader.engine.start(request,retries:1,progress:progressHandler(id),finish:finishHandler(id,trimmed))
            return
        }

        guard let url = URL(string: trimmed) else {
            resolveFailure(id, trimmed, "链接格式无效。")
            return
        }
        if store != nil { ActivityLog.append("INFO  开始下载 · " + quality.shortLabel) }
        let host = url.host ?? ""
        let pinnedFormat = currentJob?.format
        if ["mp4","m4v","webm","mov"].contains(url.pathExtension.lowercased()) && ResolverRegistry.shared.resolver(for: url) == nil {
            resolveTask = Task {
                let proxy = await downloader.resolveProxyURL(forHost: host)
                guard id == downloadID, !Task.isCancelled else { return }
                downloader.downloadDirect(mp4: trimmed, title: url.deletingPathExtension().lastPathComponent,
                    quality: quality, saveDir: saveDir, selectedFormat: pinnedFormat, referer: nil,
                    forceDirectConnection: proxy == nil, proxyURL: proxy,
                    onProgress: progressHandler(id), onFinish: finishHandler(id, trimmed))
            }
            return
        }

        if let resolver = ResolverRegistry.shared.resolver(for: url) {
            statusLine = "正在解析 \(resolver.displayName)…"
            let selectedQuality = quality
            let codecPref = codecPreference
            resolveTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let outcome = try await resolver.resolve(url, context: ResolveContext(quality: selectedQuality, proxyURL: nil, selectedFormat: pinnedFormat))
                    guard id == self.downloadID, !Task.isCancelled else { return }
                    switch outcome {
                    case .direct(let mp4, let title, let referer, let headers, let forceDirect):
                        self.downloader.downloadDirect(
                            mp4: mp4,
                            title: title,
                            quality: self.quality,
                            saveDir: self.saveDir,
                            selectedFormat: pinnedFormat,
                            referer: referer,
                            headers: headers,
                            forceDirectConnection: forceDirect,
                            onProgress: self.progressHandler(id),
                            onFinish: self.finishHandler(id, trimmed)
                        )
                    case .ytdlp(let targetURL, let headers):
                        self.downloader.download(
                            url: targetURL,
                            quality: self.quality,
                            saveDir: self.saveDir,
                            codecPreference: codecPref,
                            selectedFormat: pinnedFormat,
                            extraHeaders: headers,
                            onProgress: self.progressHandler(id),
                            onFinish: self.finishHandler(id, trimmed)
                        )
                    case .unsupported(let reason):
                        self.resolveFailure(id, trimmed, reason)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard id == self.downloadID, !Task.isCancelled else { return }
                    self.resolveFailure(id, trimmed, error.localizedDescription)
                }
            }
            return
        }

        downloader.download(url: trimmed,
                            quality: quality,
                            saveDir: saveDir,
                            codecPreference: codecPreference,
                            selectedFormat: pinnedFormat,
                            onProgress: progressHandler(id)) { [weak self] result in
            Task { @MainActor in
                guard let self, id == self.downloadID else { return }
                switch result {
                case .success:
                    self.finishHandler(id, trimmed)(result)
                case .failure(let msg):
                    guard Sniffer.shouldFallbackToSniffer(forError: msg) else {
                        self.finishHandler(id, trimmed)(result)
                        return
                    }
                    self.statusLine = "正在嗅探网页视频资源…"
                    self.progress = -1
                    self.resolveTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        let proxy = await self.downloader.resolveProxyURL(forHost: host)
                        let sniffed = await Sniffer.sniff(url: url, proxyURL: proxy)
                        guard id == self.downloadID, !Task.isCancelled else { return }
                        guard let media = sniffed else {
                            self.finishHandler(id, trimmed)(.failure("\(msg)\n（已尝试网页资源嗅探，未发现可下载媒体。）"))
                            return
                        }
                        var headers: [String: String] = [
                            "User-Agent": media.userAgent,
                            "Referer": media.referer,
                        ]
                        if let cookies = media.cookies, !cookies.isEmpty {
                            headers["Cookie"] = cookies
                        }
                        if media.kind == .direct {
                            self.downloader.downloadDirect(
                                mp4: media.url,
                                title: media.title ?? url.host ?? "video",
                                quality: self.quality,
                                saveDir: self.saveDir,
                                selectedFormat: pinnedFormat,
                                referer: media.referer,
                                headers: headers,
                                forceDirectConnection: Sites.isCNHost(host),
                                proxyURL: proxy,
                                onProgress: self.progressHandler(id),
                                onFinish: self.finishHandler(id, trimmed)
                            )
                        } else {
                            self.downloader.download(
                                url: media.url,
                                quality: self.quality,
                                saveDir: self.saveDir,
                                codecPreference: self.codecPreference,
                                selectedFormat: pinnedFormat,
                                extraHeaders: headers,
                                onProgress: self.progressHandler(id),
                                onFinish: self.finishHandler(id, trimmed)
                            )
                        }
                    }
                }
            }
        }
    }

    private func progressHandler(_ id: Int) -> (Double?, String?) -> Void {
        { [weak self] pct, line in
            Task { @MainActor in
                guard let self, id == self.downloadID else { return }
                if let pct { self.progress = pct }
                if let line {
                    self.statusLine = line
                    if let speed = Downloader.parseSpeed(line) {
                        self.downloadSpeed = speed
                    }
                }
            }
        }
    }

    private func finishHandler(_ id: Int, _ link: String) -> (DownloadResult) -> Void {
        { [weak self] result in
            Task { @MainActor in
                guard let self, id == self.downloadID else { return }
                var result = result
                if case .success(let name) = result, let job = self.currentJob,
                   job.media.comments != .off || job.media.clip {
                    guard let tool = self.downloader.mediaTool else { self.resolveFailure(id,link,"找不到 ffmpeg"); return }
                    self.progress = -1
                    self.statusLine = "正在处理视频…"
                    let task = Task { @MainActor in
                        do {
                            let final = try await self.exporter.export(file:job.directory.appendingPathComponent(name),job:job,tool:tool) {
                                self.mediaNotice = $0
                            }
                            result = .success(final)
                        } catch { result = .failure(Privacy.clean(error.localizedDescription)) }
                    }
                    self.resolveTask = task
                    await task.value
                    guard id == self.downloadID else { return }
                }
                if case .failure(let detail) = result {
                    let safe = Privacy.clean(detail)
                    if self.store != nil { ActivityLog.append("ERROR  " + DownloadErrorClassifier.classify(safe).category.rawValue) }
                    result = .failure(safe)
                    self.completeJob(failed: true)
                }
                else { self.completeJob(failed: false) }
                self.progress = 0
                self.downloadSpeed = ""
                if self.queueTotal > 0 {
                    switch result {
                    case .success(let name):
                        self.queueSucceeded += 1
                        self.recordRecentDownload(name: name, url: link)
                    case .failure(let msg):
                        self.queueFailures.append((link, msg))
                    }
                    self.isDownloading = false
                    self.statusLine = ""
                    self.startNextInQueue()
                } else {
                    self.isDownloading = false
                    self.endDownloadActivity()
                    switch result {
                    case .success(let name):
                        self.statusLine = "完成"
                        self.recordRecentDownload(name: name, url: link)
                        Notify.send(title: "下载完成", body: name, fileDir: self.saveDir)
                    case .failure(let msg):
                        self.statusLine = ""
                        self.lastError = msg
                        self.lastClassifiedError = DownloadErrorClassifier.classify(msg)
                        self.errorActionStatus = ""
                        self.errorActionFailed = false
                    }
                }
            }
        }
    }

    func cancelDownload() {
        resolveTask?.cancel()
        resolveTask = nil
        downloadID += 1
        exporter.cancel()
        downloader.cancel()
        running = []
        checkpoint()
        isDownloading = false
        progress = 0
        downloadSpeed = ""
        statusLine = "已取消"
        endDownloadActivity()
        if queueTotal > 0 {
            if queueSucceeded + queueFailures.count > 0 {
                queueSummary = QueueSummary(succeeded: queueSucceeded,
                                            failed: queueFailures.count,
                                            failures: queueFailures.map { "\(URL(string:$0.link)?.host ?? "任务") —— \($0.message)" })
            }
            queueTotal = 0
            running = []
            queueFailures = []
        }
    }

    func updateCore(retryAfterSuccess: Bool = false) {
        guard !updatingCore else { return }
        updatingCore = true
        statusLine = "正在更新下载内核…"
        if retryAfterSuccess {
            errorActionFailed = false
            errorActionStatus = "正在更新下载内核，完成后将自动重试…"
        }
        downloader.updateCore { [weak self] ok, msg in
            Task { @MainActor in
                guard let self else { return }
                self.updatingCore = false
                self.statusLine = msg
                self.readCoreVersion()
                if retryAfterSuccess {
                    if ok {
                        self.errorActionFailed = false
                        self.errorActionStatus = "\(msg)，正在重新开始下载…"
                        self.retryLastFailedDownload()
                    } else {
                        self.errorActionFailed = true
                        self.errorActionStatus = msg
                    }
                }
            }
        }
    }

    private func readCoreVersion() {
        downloader.coreVersion { [weak self] v in
            Task { @MainActor in self?.coreVersion = v }
        }
    }

    func refreshDenoStatus() {
        if let path = DenoRuntimeManager.locateExistingDeno(appSupportBin: downloader.managedBinDir) {
            denoStatus = "已就绪（\(URL(fileURLWithPath: path).path)）"
        } else {
            denoStatus = "未安装（YouTube 高阶挑战需要）"
        }
    }

    func installDenoRuntime(retryAfterSuccess: Bool = false) {
        guard !installingDeno else { return }
        installingDeno = true
        denoStatus = "正在下载并校验 Deno \(DenoRuntimeManager.pinnedVersion)…"
        if retryAfterSuccess {
            errorActionFailed = false
            errorActionStatus = "正在安装 Deno，完成后将自动重试…"
        }
        let binDir = downloader.managedBinDir
        Task { @MainActor [weak self] in
            guard let self else { return }
            let proxy = await self.downloader.resolveProxyURL(forHost: "github.com")
            do {
                let path = try await DenoRuntimeManager.ensureInstalled(appSupportBin: binDir, proxyURL: proxy)
                self.denoStatus = "已安装（\(path)）"
                self.installingDeno = false
                if retryAfterSuccess {
                    self.errorActionFailed = false
                    self.errorActionStatus = "Deno 已安装，正在重新开始下载…"
                    self.retryLastFailedDownload()
                }
            } catch {
                let msg = "安装失败：\(error.localizedDescription)"
                self.denoStatus = msg
                self.installingDeno = false
                if retryAfterSuccess {
                    self.errorActionFailed = true
                    self.errorActionStatus = msg
                }
            }
        }
    }

    // MARK: - 阶段 2：格式探测 / 合集选集 / 图文原图 / 错误动作

    func probeFormats(for urlString: String? = nil, forcePlaylist: Bool = false) {
        let target = (urlString ?? Sites.allURLs(in: urlText).first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, let parsed = URL(string: target) else {
            probeError = "请先输入有效链接。"
            return
        }
        probeTask?.cancel()
        isProbing = true
        probeError = ""
        probedMedia = nil
        probedURL = target
        selectedFormatID = nil
        playlistEntries = []
        selectedPlaylistIDs = []
        galleryPost = nil
        selectedGalleryIDs = []

        let isCollection = forcePlaylist || PlaylistDetector.looksLikeCollection(parsed)
        probeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await self.downloader.probe(url: target, flatPlaylist: isCollection)
                guard !Task.isCancelled else { return }
                self.probedMedia = result
                if !result.entries.isEmpty {
                    self.playlistTitle = result.title
                    self.playlistEntries = result.entries
                    self.selectedPlaylistIDs = Set(result.entries.map(\.id))
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.probeError = Privacy.clean(error.localizedDescription)
            }
            self.isProbing = false
        }
    }

    func probeGallery(for urlString: String? = nil) {
        let target = (urlString ?? Sites.allURLs(in: urlText).first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, let parsed = URL(string: target) else {
            probeError = "请先输入有效图文链接。"
            return
        }
        probeTask?.cancel()
        isProbing = true
        probeError = ""
        probedMedia = nil
        probedURL = target
        playlistEntries = []
        galleryPost = nil
        selectedGalleryIDs = []

        let host = parsed.host ?? ""
        probeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let proxy = await self.downloader.resolveProxyURL(forHost: host)
            do {
                let post = try await GalleryResolver.fetchGallery(url: parsed, proxyURL: proxy)
                guard !Task.isCancelled else { return }
                self.galleryPost = post
                self.selectedGalleryIDs = Set(post.images.map(\.id))
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.probeError = Privacy.clean(error.localizedDescription)
            }
            self.isProbing = false
        }
    }

    func enqueueSelectedPlaylistEntries() {
        let picked = playlistEntries.filter { selectedPlaylistIDs.contains($0.id) }
        guard !picked.isEmpty else { return }
        selectedFormatID = nil
        replaceURLText(picked.map(\.url).joined(separator: "\n"))
        startDownload()
    }

    func downloadSelectedGalleryImages() {
        guard let post = galleryPost, !isDownloading else { return }
        let picked = post.images.filter { selectedGalleryIDs.contains($0.id) }
        guard !picked.isEmpty else { return }

        guard !isUpdatingApp else { return }
        var job = PendingJob(link:post.sourceURL,quality:quality,codec:codecPreference,directory:saveDir)
        job.gallery = picked
        job.galleryTitle = post.title
        launch([job])
    }

    private func beginGallery(_ picked:[GalleryImage],title:String,source:String,id:Int) {
        statusLine = "准备下载 \(picked.count) 张原图…"
        let saveDir = self.saveDir
        let host = URL(string: source)?.host ?? ""
        resolveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let proxy = await self.downloader.resolveProxyURL(forHost: host)
            do {
                let files = try await GalleryResolver.downloadImages(
                    picked,
                    title: title,
                    referer: source,
                    saveDir: saveDir,
                    proxyURL: proxy,
                    onProgress: { done, total in
                        Task { @MainActor [weak self] in
                            guard let self, id == self.downloadID else { return }
                            self.progress = Double(done) / Double(max(1, total))
                            self.statusLine = "已保存原图 \(done)/\(total) 张"
                        }
                    }
                )
                guard id == self.downloadID, !Task.isCancelled else { return }
                guard let directory = files.first?.deletingLastPathComponent() else {
                    throw MediaError("未能保存原图，请重新解析链接。")
                }
                self.finishHandler(id,source)(.success(directory.lastPathComponent))
            } catch is CancellationError {
                return
            } catch {
                guard id == self.downloadID, !Task.isCancelled else { return }
                self.resolveFailure(id, source, error.localizedDescription)
            }
        }
    }

    func retryLastFailedDownload() {
        guard !isDownloading, !isUpdatingApp else { return }
        if var job = suspended.last(where: { $0.link == lastActiveURL }) {
            if job.gallery == nil && job.torrentFiles == nil {
                job.quality = quality
                job.codec = codecPreference
                if let fmt = activeSelectedFormat(for: job.link) { job.format = fmt }
            }
            suspended.removeAll { $0.id == job.id }
            launch([job])
            return
        }
        if !lastActiveURL.isEmpty, linkLines.isEmpty {
            replaceURLText(lastActiveURL)
        }
        startDownload()
    }

    func performErrorAction(_ action: ErrorAction) {
        switch action {
        case .retry:
            retryLastFailedDownload()
        case .enableChromeAndRetry:
            UserDefaults.standard.set(true, forKey: "VideoGrab.chromeFallback")
            retryLastFailedDownload()
        case .updateCore:
            updateCore(retryAfterSuccess: true)
        case .installDeno:
            installDenoRuntime(retryAfterSuccess: true)
        case .openSettings:
            MainWindowController.shared.show(tab: .settings, settingsPage: 0)
        case .openAccounts:
            MainWindowController.shared.show(tab: .settings, settingsPage: 2)
        case .openFullDiskAccess:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    // MARK: - 应用更新

    func checkForUpdates() {
        guard !checkingUpdate, !isUpdatingApp else { return }
        checkingUpdate = true
        if case .available = updateFlow {} else { updateFlow = .idle }
        updateMessage = ""
        UpdateChecker.check { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.checkingUpdate = false
                switch result {
                case .upToDate:
                    self.showTransientUpdateMessage("已是最新版本 v\(UpdateChecker.currentVersion)", error: false)
                case .available(let release):
                    self.pendingRelease = release
                    self.updateFlow = .available(release)
                case .failure(let msg):
                    self.showTransientUpdateMessage(msg, error: true)
                }
            }
        }
    }

    func startAutoUpdate() {
        guard !isDownloading else { return }
        guard case .available(let release) = updateFlow,
              let zip = release.zipURL, let hash = release.sha256,
              !isDownloading else { return }
        updateFlow = .downloading(0)
        SelfUpdater.shared.downloadAndInstall(zipURL: zip, sha256: hash, version: release.version) { [weak self] event in
            Task { @MainActor in
                guard let self else { return }
                switch event {
                case .progress(let p):
                    if case .downloading = self.updateFlow { self.updateFlow = .downloading(p) }
                case .installing:
                    self.updateFlow = .installing
                case .failed(let msg):
                    if let pending = self.pendingRelease { self.updateFlow = .available(pending) }
                    self.showTransientUpdateMessage(msg, error: true)
                case .cancelled:
                    if let pending = self.pendingRelease { self.updateFlow = .available(pending) }
                }
            }
        }
    }

    func cancelAutoUpdate() {
        guard case .downloading = updateFlow else { return }
        SelfUpdater.shared.cancel()
    }

    var showUpdateBanner: Bool {
        if case .idle = updateFlow { return false }
        return true
    }

    private func showTransientUpdateMessage(_ msg: String, error: Bool) {
        updateIsError = error
        updateMessage = msg
        clearUpdateMsgTask?.cancel()
        clearUpdateMsgTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            updateMessage = ""
        }
    }

    func openReleasePage() {
        let url: URL?
        switch updateFlow {
        case .available(let release): url = release.pageURL
        default: url = pendingRelease?.pageURL
        }
        if let url { NSWorkspace.shared.open(url) }
    }

    func dismissRelease() {
        if case .downloading = updateFlow {
            SelfUpdater.shared.cancel()
        }
        if case .installing = updateFlow { return }
        updateFlow = .idle
    }
}

struct RecentDownload: Identifiable, Equatable, Codable {
    let id: UUID
    let name: String
    let url: String
    let saveDir: URL
    let date: Date
}

struct QueueSummary: Equatable {
    let succeeded: Int
    let failed: Int
    let failures: [String]
}

enum UpdateFlow: Equatable {
    case idle
    case available(UpdateChecker.Release)
    case downloading(Double)
    case installing
}
