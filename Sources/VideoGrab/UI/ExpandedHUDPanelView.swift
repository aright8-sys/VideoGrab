import SwiftUI
import UniformTypeIdentifiers

struct ExpandedHUDPanelView: View {
    @ObservedObject var state: AppState
    @ObservedObject var controller: HUDPanelController
    let isDropTargeted: Bool
    let isNotchAttached: Bool
    let compact: Bool
    let width: CGFloat
    @State private var editorHeight: CGFloat?

    private var links: [String] { Sites.allURLs(in: state.urlText) }
    private var torrent: Bool {
        guard let target = TorrentLink.normalize(state.urlText) else { return false }
        return !target.hasPrefix("http")
    }
    private var canStart: Bool {
        guard !state.isUpdatingApp, !state.restoringStorage, !state.needsStorageRetry else { return false }
        return state.quickResume || torrent || (!links.isEmpty && (state.media.valid || state.quality == .audio))
    }
    private var useWings: Bool {
        isNotchAttached && controller.notchTopInset >= 28 && width - controller.notchWidth >= 232
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: useWings ? controller.notchTopInset : 30)
                .padding(.top, useWings ? 0 : (isNotchAttached ? controller.notchTopInset : 0) + 9)
                .padding(.bottom, useWings ? 9 : 11)
                .fixedSize(horizontal: false, vertical: true)

            // 按固定画布决定滚动容器，避免收放动画中反复创建 NSClipView。
            if state.isDownloading {
                transfer.fixedSize(horizontal: false, vertical: true)
            } else if compact {
                ScrollView {
                    editor.fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { editorHeight = $0 }
                }
                .frame(maxHeight: editorHeight)
                .scrollBounceBehavior(.basedOnSize)
            } else {
                editor.fixedSize(horizontal: false, vertical: true)
            }
            footer
                .padding(.top, 11)
                .padding(.bottom, 10)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .frame(width: width)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.white)
        .buttonStyle(.plain)
    }

    private var header: some View {
        HStack(spacing: 0) {
            Image(systemName: "arrow.down.to.line")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .frame(width: 21, height: 21)
                .background(HUDTheme.brand, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            Text("VideoGrab")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .tracking(-0.25)
                .padding(.leading, 7)
            Spacer(minLength: 4)
            HStack(spacing: 3) {
                HUDIconButton(icon: "clock.arrow.circlepath", title: "历史记录") { show(.history) }
                HUDIconButton(icon: controller.isPinned ? "pin.fill" : "pin",
                              title: controller.isPinned ? "取消置顶" : "置顶面板", active: controller.isPinned) {
                    controller.togglePinned()
                }
                HUDIconButton(icon: "macwindow", title: "打开主窗口") { show(.downloads) }
            }
        }
        .lineLimit(1)
    }

    private func show(_ tab: MainWindowTab) {
        if !controller.isPinned { controller.collapse() }
        MainWindowController.shared.show(tab: tab)
    }

    private var editor: some View {
        VStack(spacing: 12) {
            feedback
            HUDLinkEditor(state: state, targeted: isDropTargeted) {
                if canStart { state.startDownload() }
            }
            controls
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button { state.chooseSaveDir() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                    Text(state.saveDir.lastPathComponent.isEmpty ? state.saveDir.path : state.saveDir.lastPathComponent)
                        .lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }.frame(minHeight: 24).contentShape(Rectangle())
            }
            .help("更改保存目录 · \(state.saveDir.path)")
            .accessibilityLabel("保存到 \(state.saveDir.path)")
            .disabled(state.isDownloading)
            Spacer(minLength: 0)
            if links.count == 1 && !state.isDownloading && !torrent && !state.quickResume {
                Button {
                    show(.workspace)
                    state.probeFormats()
                } label: {
                    Label("格式与选集", systemImage: "slider.horizontal.3")
                        .foregroundStyle(HUDTheme.accent)
                }
                .fixedSize().disabled(state.isProbing)
            }
            Toggle("自动收集链接", isOn: Binding(
                get: { state.clipboardWatchEnabled }, set: { state.setClipboardWatch($0) }
            ))
            .toggleStyle(HUDSwitchStyle())
            .fixedSize()
            .help("自动收集剪贴板中的视频链接")
            .accessibilityLabel("自动收集剪贴板链接")
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(HUDTheme.secondary)
        .padding(.top, 7)
        .overlay(alignment: .top) { Rectangle().fill(HUDTheme.hairline).frame(height: 0.5) }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            if state.quickResume || torrent {
                Label(state.quickResume ? "已暂停 · 保留原设置" : "磁力与种子",
                      systemImage: state.quickResume ? "pause.circle" : "square.stack")
                    .foregroundStyle(HUDTheme.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 2) {
                    ForEach(Quality.allCases) { quality in
                        let selected = state.quality == quality
                        Button {
                            state.quality = quality
                            state.selectedFormatID = nil
                        } label: {
                            Text(quality == .best ? "原画" : quality.shortLabel)
                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? .white : HUDTheme.secondary)
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? Color.white.opacity(0.15) : .clear))
                                .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help(quality.rawValue)
                    }
                }
                .padding(3)
                .background(HUDTheme.surface, in: HUDTheme.field)
            }

            Button { state.startDownload() } label: {
                HStack(spacing: 6) {
                    Image(systemName: state.quickResume ? "play.fill" : torrent ? "list.bullet" : "arrow.down.to.line")
                        .font(.system(size: 12, weight: .bold))
                    Text(buttonTitle).lineLimit(1)
                }
                .font(.system(size: 12.5, weight: .semibold))
                .frame(width: 112, height: 34)
                .foregroundStyle(canStart ? .white : HUDTheme.secondary)
                .background {
                    if canStart {
                        HUDTheme.field.fill(HUDTheme.brand)
                    } else {
                        HUDTheme.field.fill(Color.white.opacity(0.10))
                    }
                }
                .contentShape(HUDTheme.field)
            }
            .disabled(!canStart)
        }
    }

    private var buttonTitle: String {
        if state.quickResume { return "继续下载" }
        if torrent { return "选择文件" }
        return links.count > 1 ? "下载 \(links.count) 项" : "下载"
    }

    private var transfer: some View {
        let fraction = min(max(state.progress, 0), 1)
        let host = URL(string: state.lastActiveURL)?.host?.replacingOccurrences(of: "www.", with: "")
        let title = state.currentJob?.torrentTitle ?? state.currentJob?.galleryTitle ?? host ?? "下载任务"
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: state.quality == .audio ? "waveform" : "arrow.down")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HUDTheme.accent)
                    .frame(width: 34, height: 34)
                    .background(HUDTheme.accent.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .semibold)).truncationMode(.middle)
                    HStack(spacing: 6) {
                        if state.queueTotal > 0 {
                            Text("第 \(state.queueIndex) / \(state.queueTotal) 项").fixedSize()
                        }
                        Text(state.statusLine.isEmpty ? "下载中" : state.statusLine)
                            .help(state.statusLine)
                            .truncationMode(.middle)
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(HUDTheme.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if state.canPause {
                    HUDIconButton(icon: "pause.fill", title: "暂停下载", raised: true) { state.pauseDownload() }
                }
                HUDIconButton(icon: "xmark", title: "取消下载", raised: true) { state.cancelDownload() }
            }
            HStack(spacing: 12) {
                if state.progress < 0 {
                    ProgressView().progressViewStyle(.linear).tint(HUDTheme.accent)
                } else {
                    GeometryReader { geo in
                        Capsule().fill(.white.opacity(0.12))
                            .overlay(alignment: .leading) {
                                Capsule().fill(HUDTheme.brand).frame(width: geo.size.width * fraction)
                            }
                    }
                    .frame(height: 5)
                    .accessibilityLabel("下载进度")
                    Text(fraction, format: .percent.precision(.fractionLength(0)))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                }
                if !state.downloadSpeed.isEmpty && !state.statusLine.contains(state.downloadSpeed) && state.progress >= 0 {
                    Text(state.downloadSpeed).foregroundStyle(HUDTheme.accent)
                }
            }.frame(height: 18)
        }
        .monospacedDigit()
        .padding(.vertical, 6)
    }

    @ViewBuilder private var feedback: some View {
        if state.needsStorageRetry || state.restoringStorage {
            notice(symbol: "lock", color: HUDTheme.warning) {
                Text(state.restoringStorage ? "正在读取本机数据，如有系统提示，请允许访问钥匙串。" : state.storageError)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if state.needsStorageRetry {
                    Button("重试") { state.restoreStorage() }.foregroundStyle(HUDTheme.accent)
                }
            }
        } else if !state.lastError.isEmpty && (state.lastActiveURL.isEmpty || links.contains(state.lastActiveURL) || links.isEmpty) {
            let error = DownloadErrorClassifier.classify(state.lastError)
            notice(symbol: "exclamationmark", color: HUDTheme.warning) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(error.title).fontWeight(.semibold)
                    Text(error.suggestion).foregroundStyle(HUDTheme.secondary).font(.system(size: 11.5, weight: .regular))
                        .fixedSize(horizontal: false, vertical: true)
                    if !state.errorActionStatus.isEmpty {
                        HStack(spacing: 6) {
                            if state.updatingCore || state.installingDeno {
                                ProgressView().controlSize(.mini).tint(HUDTheme.accent)
                            }
                            Text(state.errorActionStatus)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(state.errorActionFailed ? HUDTheme.warning : HUDTheme.accent)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    HStack(spacing: 14) {
                        if let action = error.primaryAction { errorButton(action) }
                        if let action = error.secondaryAction { errorButton(action) }
                        if let action = error.tertiaryAction { errorButton(action) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let summary = state.queueSummary {
            let failed = summary.failed > 0
            notice(symbol: failed ? "exclamationmark" : "checkmark", color: failed ? HUDTheme.warning : HUDTheme.success) {
                Text(failed ? "已完成 \(summary.succeeded) 项，\(summary.failed) 项失败" : "已完成 \(summary.succeeded) 项下载")
                Spacer()
                Button(failed ? "查看任务" : "查看记录") { show(failed ? .downloads : .history) }
                    .foregroundStyle(HUDTheme.accent)
            }
        } else if let item = state.lastFinishedItem {
            completedFile(item)
        } else if !links.isEmpty && !state.media.valid && state.quality != .audio && !state.quickResume && !torrent {
            notice(symbol: "exclamationmark", color: HUDTheme.warning) {
                Text("请检查片段时间或字幕语言")
                Spacer()
                Button("修改") { show(.downloads) }.foregroundStyle(HUDTheme.accent)
            }
        }
    }

    private func completedFile(_ item: RecentDownload) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 15))
                    .foregroundStyle(HUDTheme.success)
                Text("下载完成").fontWeight(.semibold).foregroundStyle(HUDTheme.success)
                if !item.platform.isEmpty {
                    Text("·  \(item.platform)").font(.system(size: 11.5)).lineLimit(1)
                        .foregroundStyle(HUDTheme.secondary)
                }
                Spacer(minLength: 0)
                if item.isPlayable {
                    Button {
                        if !NSWorkspace.shared.open(item.local) { state.reveal(item) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill").font(.system(size: 9))
                            Text("打开")
                        }
                        .padding(.horizontal, 10).frame(height: 25)
                        .background(Color.white.opacity(0.11), in: Capsule())
                    }.fixedSize().help("打开下载的媒体文件")
                }
                HUDIconButton(icon: "folder", title: "在访达中显示") { state.reveal(item) }
                HUDIconButton(icon: "xmark", title: "收起完成提示") { state.lastFinishedItem = nil }
            }
            Text(item.name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.94))
                .lineLimit(3).truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .help(item.name)
        }
        .padding(.horizontal, 12).padding(.top, 7).padding(.bottom, 12)
        .background(
            LinearGradient(colors: [HUDTheme.success.opacity(0.14), HUDTheme.success.opacity(0.05)],
                           startPoint: .topLeading, endPoint: .bottomTrailing), in: HUDTheme.card
        )
        .overlay(HUDTheme.card.strokeBorder(HUDTheme.success.opacity(0.21), lineWidth: 0.5))
    }

    private func notice<Content: View>(symbol: String, color: Color, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.black.opacity(0.85))
                .frame(width: 23, height: 23)
                .background(color, in: Circle())
                .accessibilityHidden(true)
            content()
        }
        .padding(.vertical, 10).padding(.horizontal, 11)
        .background(
            LinearGradient(colors: [color.opacity(0.15), color.opacity(0.055)], startPoint: .leading, endPoint: .trailing),
            in: HUDTheme.card
        )
        .overlay(HUDTheme.card.strokeBorder(color.opacity(0.16), lineWidth: 0.5))
    }

    private func errorButton(_ action: ErrorAction) -> some View {
        let busy = state.updatingCore || state.installingDeno || state.isUpdatingApp
        let title = action.activeButtonTitle(updatingCore: state.updatingCore, installingDeno: state.installingDeno)
        return Button(title) {
            if (action == .openSettings || action == .openAccounts || action == .openFullDiskAccess) && !controller.isPinned {
                controller.collapse()
            }
            state.performErrorAction(action)
        }
        .foregroundStyle(busy ? HUDTheme.secondary : HUDTheme.accent)
        .disabled(busy)
    }
}

private extension RecentDownload {
    var isPlayable: Bool {
        guard let type = UTType(filenameExtension: local.pathExtension) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .audio)
    }
}

private struct HUDLinkEditor: View {
    @ObservedObject var state: AppState
    let targeted: Bool
    let submit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if state.linkLines.count > 1 {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(state.linkLines.enumerated()), id: \.element.id) { index, line in
                            HStack(spacing: 8) {
                                Text(String(format: "%02d", index + 1))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(HUDTheme.secondary)
                                TextField("链接", text: state.lineBinding(line.id)).onSubmit(submit)
                                HUDIconButton(icon: "xmark", title: "移除第 \(index + 1) 条链接") {
                                    state.linkLines.removeAll { $0.id == line.id }
                                }
                            }.frame(height: 32)
                        }
                    }.padding(.horizontal, 11)
                }
                .frame(height: CGFloat(min(state.linkLines.count, 3)) * 32)
                .scrollBounceBehavior(.basedOnSize)
                Divider()
                HStack(spacing: 14) {
                    Text("\(Sites.allURLs(in: state.urlText).count) 条链接").foregroundStyle(HUDTheme.secondary)
                    Spacer()
                    Button("清空") { state.clearLinks() }.foregroundStyle(HUDTheme.secondary)
                    pasteButton
                }.font(.system(size: 11.5)).padding(.horizontal, 12).frame(height: 32)
            } else {
                HStack(spacing: 9) {
                    Image(systemName: targeted ? "arrow.down.doc" : "link")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(targeted || focused ? HUDTheme.accent : HUDTheme.secondary)
                    TextField("", text: state.urlBinding, axis: .vertical)
                        .lineLimit(1...2)
                        .overlay(alignment: .leading) {
                            if state.linkLines.isEmpty {
                                Text(targeted ? "松手添加链接" : "粘贴或拖入视频链接")
                                    .foregroundStyle(.white.opacity(0.60)).lineLimit(1)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .focused($focused)
                        .onSubmit(submit)
                        .accessibilityLabel("视频链接")
                        .accessibilityHint("粘贴或拖入视频链接")
                    if !state.linkLines.isEmpty {
                        HUDIconButton(icon: "xmark.circle.fill", title: "清空链接") { state.clearLinks() }
                    }
                    Rectangle().fill(HUDTheme.hairline).frame(width: 1, height: 15)
                    pasteButton
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .frame(minHeight: 42)
            }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 12.5, weight: .regular))
        .disabled(state.isUpdatingApp)
        .background(HUDTheme.surface, in: HUDTheme.card)
        .overlay(HUDTheme.card.strokeBorder(
            targeted || focused ? HUDTheme.accent.opacity(0.8) : HUDTheme.hairline, lineWidth: 1))
    }

    private var pasteButton: some View {
        let empty = state.linkLines.isEmpty
        return Button {
            guard let text = NSPasteboard.general.string(forType: .string) else { return }
            if empty { state.replaceURLText(text) } else { state.ingestDroppedText(text) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: empty ? "doc.on.clipboard" : "plus")
                    .font(.system(size: 11, weight: .semibold))
                Text(empty ? "粘贴" : "追加")
            }
            .frame(minHeight: 26)
            .foregroundStyle(HUDTheme.accent)
            .contentShape(Rectangle())
        }
        .fixedSize()
        .help(empty ? "粘贴剪贴板内容" : "从剪贴板追加链接并去重")
    }
}

private struct HUDIconButton: View {
    let icon: String
    let title: String
    var active = false
    var raised = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? HUDTheme.accent : hovered ? .white : HUDTheme.secondary)
                .frame(width: 27, height: 26)
                .background(
                    active ? HUDTheme.accent.opacity(0.18) : hovered || raised ? Color.white.opacity(0.11) : .clear,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .help(title).accessibilityLabel(title)
        .onHover { hovered = $0 }
    }
}

// 非激活的悬浮窗也要能一眼区分开关状态。
private struct HUDSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 7) {
                configuration.label
                Capsule()
                    .fill(configuration.isOn ? Color.vgBlue : .white.opacity(0.21))
                    .frame(width: 27, height: 16)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).padding(2).frame(width: 16, height: 16)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: configuration.isOn)
            }
            .frame(minHeight: 24).contentShape(Rectangle())
        }
        .accessibilityValue(configuration.isOn ? "已开启" : "已关闭")
    }
}
