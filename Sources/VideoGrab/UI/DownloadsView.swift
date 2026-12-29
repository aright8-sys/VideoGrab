import SwiftUI

struct DownloadsView: View {
    @ObservedObject var state: AppState
    @ObservedObject var router: MainWindowRouter
    @FocusState private var focused: Bool
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme
    private var links: [String] { Sites.allURLs(in: state.urlText) }
    private var torrent: Bool { TorrentLink.normalize(state.urlText) != nil }
    private var canStart: Bool {
        guard !state.isUpdatingApp, !state.restoringStorage, !state.needsStorageRetry else { return false }
        return state.quickResume || torrent || (!links.isEmpty && (state.media.valid || state.quality == .audio))
    }
    private var color: Color { .accentColor }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("下载").font(.system(size: 23, weight: .semibold))
                    Spacer()
                    Button {
                        state.chooseSaveDir()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                            Text(state.saveDir.lastPathComponent).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                        }.foregroundStyle(.secondary)
                    }.buttonStyle(.plain).disabled(state.isDownloading).help(state.saveDir.path)
                }
                composer
                if !torrent && !state.isDownloading { ExportControls(state: state) }
                if state.restoringStorage {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取本机数据。如有系统提示，请允许访问钥匙串。")
                            .foregroundStyle(.secondary)
                    }
                } else if !state.storageError.isEmpty {
                    HStack {
                        Text(state.storageError).foregroundStyle(.orange)
                        if state.needsStorageRetry { Button("重试") { state.restoreStorage() } }
                    }
                }
                if !state.mediaNotice.isEmpty { Text(state.mediaNotice).foregroundStyle(.secondary) }
                if !state.lastError.isEmpty && !state.isDownloading {
                    let error = DownloadErrorClassifier.classify(state.lastError)
                    let busy = state.updatingCore || state.installingDeno || state.isUpdatingApp
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(error.title).fontWeight(.medium)
                            Text(error.suggestion).font(.callout).foregroundStyle(.secondary)
                            if !state.errorActionStatus.isEmpty {
                                HStack(spacing: 6) {
                                    if state.updatingCore || state.installingDeno {
                                        ProgressView().controlSize(.small)
                                    }
                                    Text(state.errorActionStatus)
                                        .font(.callout)
                                        .foregroundStyle(state.errorActionFailed ? Color.orange : Color.accentColor)
                                }
                            }
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            if let action = error.primaryAction {
                                Button(action.activeButtonTitle(updatingCore: state.updatingCore, installingDeno: state.installingDeno)) {
                                    state.performErrorAction(action)
                                }
                                .disabled(busy)
                            }
                            if let action = error.secondaryAction {
                                Button(action.activeButtonTitle(updatingCore: state.updatingCore, installingDeno: state.installingDeno)) {
                                    state.performErrorAction(action)
                                }
                                .disabled(busy)
                            }
                            if let action = error.tertiaryAction {
                                Button(action.activeButtonTitle(updatingCore: state.updatingCore, installingDeno: state.installingDeno)) {
                                    state.performErrorAction(action)
                                }
                                .disabled(busy)
                            }
                        }
                    }.help(error.rawDetail)
                }
                if let summary = state.queueSummary {
                    Text("已完成 \(summary.succeeded) 项 · 失败 \(summary.failed) 项").foregroundStyle(.secondary)
                }
                if !state.suspended.isEmpty { waiting }
                if !state.recentDownloads.isEmpty {
                    HStack {
                        Text("最近完成").font(.headline)
                        Spacer()
                        Button("全部记录") { router.selectedTab = .history }.buttonStyle(.link)
                    }.padding(.top, 6)
                    VStack(spacing: 0) {
                        ForEach(state.recentDownloads.prefix(4)) { item in
                            HistoryRow(state: state, item: item)
                            if item.id != state.recentDownloads.prefix(4).last?.id {
                                Divider().padding(.leading, 44)
                            }
                        }
                    }.padding(.top, -12)
                } else if !state.isDownloading && state.suspended.isEmpty && state.lastError.isEmpty {
                    empty
                }
            }.frame(maxWidth: 740, alignment: .leading).padding(.horizontal, 3).padding(.vertical, 6)
                .frame(maxWidth: .infinity)
        }
        .dropDestination(for: String.self) { strings, _ in
            guard !state.isDownloading else { return false }
            let text = strings.joined(separator: "\n")
            if TorrentLink.normalize(text) != nil {
                state.replaceURLText(text)
                return true
            }
            return state.ingestDroppedText(text) > 0
        } isTargeted: {
            hovering = $0
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    Ellipse().stroke(color.opacity(0.16 - Double(i) * 0.035), lineWidth: 1)
                        .frame(width: CGFloat(54 + i * 25), height: CGFloat(13 + i * 7)).offset(y: 16)
                }
                Image(systemName: "arrow.down").font(.system(size: 27, weight: .medium, design: .rounded))
                    .foregroundStyle(color.gradient).offset(y: -4)
            }.frame(height: 66)
            Text("拖入链接，或粘贴多条一起下载").font(.callout).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).padding(.vertical, 22).accessibilityElement(children: .combine)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 14) {
            if state.isDownloading {
                active
            } else {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "link").foregroundStyle(focused ? color : .secondary).font(.system(size: 16))
                        .padding(.top, 3)
                    TextField("粘贴视频链接", text: state.urlBinding, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 15)).focused($focused).lineLimit(2...5)
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
                        .onSubmit { if canStart { state.startDownload() } }
                    Button {
                        if state.urlText.isEmpty, let text = NSPasteboard.general.string(forType: .string) {
                            state.replaceURLText(text)
                        } else {
                            state.clearLinks()
                        }
                    } label: {
                        Image(systemName: state.urlText.isEmpty ? "doc.on.clipboard" : "xmark.circle.fill")
                            .frame(width: 22, height: 22).foregroundStyle(.secondary)
                    }.buttonStyle(.plain).help(state.urlText.isEmpty ? "粘贴" : "清空")
                }
                Divider()
                HStack(spacing: 10) {
                    if !torrent {
                        Picker("画质", selection: $state.quality) {
                            ForEach(Quality.allCases) { q in Text(q == .best ? "原画" : q.shortLabel).tag(q) }
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 264)
                            .onChange(of: state.quality) { _, _ in state.selectedFormatID = nil }
                    } else {
                        Label("磁力与种子", systemImage: "square.stack")
                    }
                    Spacer(minLength: 0)
                    Button {
                        focused = false
                        state.startDownload()
                    } label: {
                        Label(
                            torrent
                                ? "选择文件"
                                : state.quickResume ? "继续" : links.count > 1 ? "下载 \(links.count) 项" : "下载",
                            systemImage: torrent ? "list.bullet" : "arrow.down"
                        )
                        .fontWeight(.semibold).frame(minWidth: 100, minHeight: 32)
                        .foregroundStyle(canStart ? Color.white : Color.secondary)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(canStart ? Color.vgBlue : Color.primary.opacity(0.07)))
                    }.buttonStyle(.plain).disabled(!canStart)
                }
                if !links.isEmpty && !torrent {
                    HStack {
                        Text("\(links.count) 条链接").foregroundStyle(.secondary)
                        if state.probedURL == links.first, let format = state.selectedFormatID {
                            Text("已选格式 \(format)")
                        }
                        Spacer()
                        Button("选择格式或分集") { router.selectedTab = .workspace }.buttonStyle(.link)
                    }.font(.callout)
                }
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(
                scheme == .dark ? Color.white.opacity(0.055) : Color.white)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    hovering || focused ? color.opacity(0.68) : Color.primary.opacity(0.10),
                    lineWidth: hovering ? 2 : 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.09 : 0.035), radius: 5, y: 2)
        .animation(.easeInOut(duration: 0.16), value: focused)
    }

    private var active: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundStyle(color)
                Text(state.currentJob?.label ?? "保存原图").font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                if state.queueTotal > 0 {
                    Text("\(state.queueIndex) / \(state.queueTotal)").monospacedDigit().foregroundStyle(.secondary)
                }
                if state.canPause {
                    Button {
                        state.pauseDownload()
                    } label: {
                        Image(systemName: "pause.fill")
                    }.help("暂停")
                }
                Button {
                    state.cancelDownload()
                } label: {
                    Image(systemName: "xmark")
                }.help("取消下载")
            }.buttonStyle(.borderless)
            if state.progress < 0 {
                ProgressView().progressViewStyle(.linear)
            } else {
                ProgressView(value: state.progress)
            }
            HStack {
                Text(state.statusLine).lineLimit(1).truncationMode(.middle)
                Spacer()
                if state.progress >= 0 { Text(state.progress, format: .percent.precision(.fractionLength(0))) }
            }.font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
    }
    private var waiting: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("待继续 · \(state.suspended.count)").font(.headline)
                Spacer()
                if state.suspended.count > 1 {
                    Button("全部继续") { state.resume() }.buttonStyle(.link).disabled(state.isDownloading)
                }
            }
            ForEach(state.suspended) { job in
                HStack(spacing: 10) {
                    Image(systemName: job.failed ? "exclamationmark.circle" : "pause.circle")
                        .foregroundStyle(job.failed ? Color.orange : .secondary)
                    Text(job.label).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(job.failed ? "重试" : "继续") { state.resume(job) }.disabled(state.isDownloading)
                    Button {
                        state.forget(job)
                    } label: {
                        Image(systemName: "xmark")
                    }.buttonStyle(.borderless).help("从列表移除，保留本地文件")
                }
            }
        }
    }
}

struct HistoryRow: View {
    @ObservedObject var state: AppState
    let item: RecentDownload
    var body: some View {
        HStack(spacing: 12) {
            Image(
                systemName: item.platform == "BT"
                    ? "folder.fill" : item.name.hasSuffix(".mp3") ? "music.note" : "film"
            )
            .foregroundStyle(Color.accentColor).frame(width: 32, height: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(item.platform)
                    Text("·")
                    Text(item.date, format: .dateTime.month().day().hour().minute())
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                state.reveal(item)
            } label: {
                Image(systemName: "folder").frame(width: 26, height: 26)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).help("在访达中显示")
            Menu {
                Button("再次使用链接") { state.reuse(item) }
                Button("移除记录", role: .destructive) { state.removeRecord(item) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 20, height: 26)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.padding(.vertical, 9)
    }
}
