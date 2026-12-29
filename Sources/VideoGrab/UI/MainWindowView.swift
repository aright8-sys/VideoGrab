import SwiftUI

enum MainWindowTab: String, CaseIterable, Identifiable {
    case downloads = "下载"
    case torrent = "磁力与种子"
    case history = "历史记录"
    case workspace = "格式与选集"
    case settings = "设置"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .downloads: return "arrow.down.circle"
        case .torrent: return "point.3.connected.trianglepath.dotted"
        case .history: return "clock.arrow.circlepath"
        case .workspace: return "square.stack.3d.up"
        case .settings: return "slider.horizontal.3"
        }
    }
}

struct MainWindowView: View {
    @ObservedObject var state: AppState
    @ObservedObject var prefs: HUDPreferences
    @ObservedObject var hudController: HUDPanelController
    @ObservedObject var router: MainWindowRouter

    @State private var historyQuery = ""
    @State private var workspaceURL = ""
    @State private var playlistFilter = ""

    @State private var platform = ""
    @Environment(\.colorScheme) private var scheme
    @State private var hovered: MainWindowTab?
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(.white).frame(width: 28, height: 28)
                    .background(Color.vgBlue.gradient, in: RoundedRectangle(cornerRadius: 8))
                Text("VideoGrab").font(.system(size: 16, weight: .semibold, design: .rounded)).tracking(-0.35)
            }.padding(.horizontal, 9).padding(.top, 19).padding(.bottom, 21)
            ForEach([MainWindowTab.downloads, .workspace, .torrent, .history]) { tab in sideButton(tab) }
            Spacer()
            Button {
                hudController.toggleExpanded()
            } label: {
                HStack {
                    Image(systemName: "rectangle.topthird.inset.filled").frame(width: 18)
                    Text("悬浮窗")
                    Spacer()
                    if prefs.globalHotkeyEnabled { Text("⌃⌥D").font(.caption.monospaced()) }
                }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 11).frame(height: 34)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
            Divider().padding(.horizontal, 9).padding(.vertical, 6)
            sideButton(.settings)
        }
        .padding(.horizontal, 12).padding(.bottom, 14).frame(width: 182)
        .background(scheme == .dark ? Color(white: 0.13) : Color(red: 0.943, green: 0.949, blue: 0.96))
    }
    private func sideButton(_ tab: MainWindowTab) -> some View {
        let selected = router.selectedTab == tab
        let count = state.suspended.count + (state.isDownloading ? 1 : 0)
        return Button {
            router.selectedTab = tab
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.icon).font(.system(size: 15, weight: .medium)).frame(width: 18)
                    .foregroundStyle(selected ? Color.white : Color.secondary)
                Text(tab.rawValue).font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer(minLength: 1)
                if tab == .downloads && count > 0 {
                    Text("\(count)").monospacedDigit().font(.caption.weight(.medium))
                }
            }
            .foregroundStyle(selected ? Color.white : (scheme == .dark ? Color(white: 0.90) : Color(white: 0.19)))
            .padding(.horizontal, 11).frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Color.vgBlue : Color.primary.opacity(hovered == tab ? 0.055 : 0))
            )
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .onHover { hovering in hovered = hovering ? tab : nil }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Color.primary.opacity(0.085)).frame(width: 1)
            Group {
                switch router.selectedTab {
                case .downloads:
                    DownloadsView(state: state, router: router).padding(.horizontal, 26).padding(.top, 16)
                case .torrent: TorrentView(state: state, router: router).padding(26)
                case .workspace: workspaceDetail.padding(.horizontal, 26).padding(.top, 22)
                case .history: historyDetail.padding(.horizontal, 26).padding(.top, 22)
                case .settings: PreferencesView(state: state, prefs: prefs, hud: hudController, router: router)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(scheme == .dark ? Color(white: 0.105) : Color(red: 0.985, green: 0.987, blue: 0.992))
        }
        .frame(minWidth: 754, minHeight: 500)
        .tint(.vgBlue)
    }

    private var filteredHistory: [RecentDownload] {
        let q = historyQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return state.recentDownloads.filter {
            (platform.isEmpty || $0.platform == platform)
                && (q.isEmpty || $0.name.localizedCaseInsensitiveContains(q)
                    || $0.url.localizedCaseInsensitiveContains(q))
        }
    }

    private var historyDetail: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("历史记录").font(.title2.weight(.semibold))
                Spacer()
                Picker("平台", selection: $platform) {
                    Text("全部平台").tag("")
                    ForEach(Set(state.recentDownloads.map(\.platform)).sorted(), id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 120)
                TextField("搜索文件名或链接", text: $historyQuery).textFieldStyle(.roundedBorder).frame(width: 176)
            }
            if filteredHistory.isEmpty {
                ContentUnavailableView(
                    state.recentDownloads.isEmpty ? "还没有下载记录" : "没有匹配的记录", systemImage: "clock.arrow.circlepath")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredHistory) { item in
                            HistoryRow(state: state, item: item)
                            Divider().padding(.leading, 44)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 格式、合集与图文工作区

    private var workspaceTargetURL: String {
        let manual = workspaceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !manual.isEmpty { return manual }
        return Sites.allURLs(in: state.urlText).first ?? ""
    }

    private var filteredPlaylistEntries: [PlaylistEntry] {
        let q = playlistFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return state.playlistEntries }
        return state.playlistEntries.filter { $0.title.lowercased().contains(q) }
    }

    private var workspaceDetail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("格式与选集")
                    .font(.title2.bold())

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            TextField("粘贴链接，默认使用下载页首条链接", text: $workspaceURL)
                                .textFieldStyle(.roundedBorder)
                            Button("格式") {
                                state.probeFormats(for: workspaceTargetURL, forcePlaylist: false)
                            }
                            .disabled(state.isProbing || workspaceTargetURL.isEmpty)

                            Button("合集") {
                                state.probeFormats(for: workspaceTargetURL, forcePlaylist: true)
                            }
                            .disabled(state.isProbing || workspaceTargetURL.isEmpty)

                            Button("图文") {
                                state.probeGallery(for: workspaceTargetURL)
                            }
                            .disabled(state.isProbing || workspaceTargetURL.isEmpty)
                        }

                        if state.isProbing {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在拉取媒体信息…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else if !state.probeError.isEmpty {
                            Text(state.probeError)
                                .font(.caption)
                                .foregroundStyle(HUDTheme.warning)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(8)
                }

                if !state.isProbing && state.probedMedia == nil && state.galleryPost == nil
                    && state.probeError.isEmpty
                {
                    ContentUnavailableView(
                        "选择要查看的内容", systemImage: "square.stack.3d.up", description: Text("查看可用画质，挑选分集，或保存图文中的原图。")
                    ).padding(.top, 55)
                }
                if let media = state.probedMedia, !media.formats.isEmpty {
                    GroupBox("\(media.title)") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("默认按“\(state.codecPreference.shortTitle)”自动选流。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if state.selectedFormatID != nil {
                                    Button("恢复自动") { state.selectedFormatID = nil }
                                        .controlSize(.small)
                                }
                                Button("下载") {
                                    if !workspaceTargetURL.isEmpty && workspaceTargetURL == state.probedURL {
                                        state.replaceURLText(workspaceTargetURL)
                                        state.startDownload()
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(state.isDownloading || workspaceTargetURL != state.probedURL)
                            }

                            ForEach(media.formats) { fmt in
                                let picked = state.selectedFormatID == fmt.id
                                Button {
                                    state.selectedFormatID = picked ? nil : fmt.id
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(picked ? HUDTheme.accent : .secondary)
                                        Text(fmt.resolutionLabel)
                                            .font(.system(size: 12, weight: .semibold))
                                            .frame(width: 70, alignment: .leading)
                                        Text(fmt.codecLabel)
                                            .font(.system(size: 11, design: .monospaced))
                                            .frame(width: 58, alignment: .leading)
                                        if fmt.isHDR {
                                            Text("HDR")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Capsule().fill(HUDTheme.warning.opacity(0.2)))
                                                .foregroundStyle(HUDTheme.warning)
                                        }
                                        Text(fmt.sizeLabel)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("#\(fmt.id) · \(fmt.ext.uppercased())")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.vertical, 4)
                                    .padding(.horizontal, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6).fill(
                                            picked ? HUDTheme.accent.opacity(0.12) : Color.clear))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                    }
                }

                if !state.playlistEntries.isEmpty {
                    GroupBox(
                        "合集选集 · \(state.playlistTitle)（已选 \(state.selectedPlaylistIDs.count)/\(state.playlistEntries.count)）"
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                TextField("筛选标题…", text: $playlistFilter)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 200)
                                Button("全选") {
                                    state.selectedPlaylistIDs = Set(filteredPlaylistEntries.map(\.id))
                                }
                                Button("全不选") {
                                    state.selectedPlaylistIDs.removeAll()
                                }
                                Spacer()
                                Button("下载选中（\(state.selectedPlaylistIDs.count) 集）") {
                                    state.enqueueSelectedPlaylistEntries()
                                    router.selectedTab = .downloads
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(state.selectedPlaylistIDs.isEmpty || state.isDownloading)
                            }

                            ForEach(filteredPlaylistEntries) { entry in
                                let checked = state.selectedPlaylistIDs.contains(entry.id)
                                Button {
                                    if checked {
                                        state.selectedPlaylistIDs.remove(entry.id)
                                    } else {
                                        state.selectedPlaylistIDs.insert(entry.id)
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(checked ? HUDTheme.accent : .secondary)
                                        Text(String(format: "%02d", entry.index))
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                        Text(entry.title)
                                            .font(.system(size: 12))
                                            .lineLimit(1)
                                        Spacer()
                                        if let dur = entry.durationLabel {
                                            Text(dur)
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 3)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                    }
                }

                if let post = state.galleryPost {
                    GroupBox(
                        "图文原图 · \(post.site) · \(post.title)（已选 \(state.selectedGalleryIDs.count)/\(post.images.count)）"
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Button("全选") {
                                    state.selectedGalleryIDs = Set(post.images.map(\.id))
                                }
                                Button("全不选") {
                                    state.selectedGalleryIDs.removeAll()
                                }
                                Spacer()
                                Button("下载选中原图（\(state.selectedGalleryIDs.count) 张）") {
                                    state.downloadSelectedGalleryImages()
                                    router.selectedTab = .downloads
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(state.selectedGalleryIDs.isEmpty || state.isDownloading)
                            }

                            ForEach(post.images) { img in
                                let checked = state.selectedGalleryIDs.contains(img.id)
                                Button {
                                    if checked {
                                        state.selectedGalleryIDs.remove(img.id)
                                    } else {
                                        state.selectedGalleryIDs.insert(img.id)
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(checked ? HUDTheme.accent : .secondary)
                                        Text(String(format: "#%02d", img.index))
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                        if img.isLivePhoto {
                                            Text("实况")
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Capsule().fill(HUDTheme.accent.opacity(0.18)))
                                                .foregroundStyle(HUDTheme.accent)
                                        }
                                        Text(URL(string: img.originalURL)?.lastPathComponent ?? "原图")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                    }
                                    .padding(.vertical, 3)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                    }
                }

            }
        }
    }
}
