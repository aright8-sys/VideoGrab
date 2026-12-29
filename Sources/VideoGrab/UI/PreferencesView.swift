import SwiftUI

struct PreferencesView: View {
    @ObservedObject var state: AppState
    @ObservedObject var prefs: HUDPreferences
    @ObservedObject var hud: HUDPanelController
    @ObservedObject var router: MainWindowRouter
    @AppStorage("VideoGrab.proxyMode") private var proxy = ProxyChoice.auto
    @AppStorage("VideoGrab.proxyURL") private var address = "http://127.0.0.1:7897"
    @State private var copied = false
    var body: some View {
        VStack(spacing: 12) {
            Picker("设置", selection: $router.settingsPage) {
                Text("通用").tag(0)
                Text("悬浮窗").tag(1)
                Text("账号").tag(2)
                Text("关于").tag(3)
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 390).padding(.top, 20)
            Form {
                switch router.settingsPage {
                case 1: appearance
                case 2: AccountsView()
                case 3: about
                default: general
                }
            }.formStyle(.grouped)
        }
    }

    @ViewBuilder private var general: some View {
        Section("下载") {
            LabeledContent("保存位置") {
                Button {
                    state.chooseSaveDir()
                } label: {
                    Label(state.saveDir.lastPathComponent, systemImage: "folder")
                }.help(state.saveDir.path)
            }
            Picker("默认画质", selection: $state.quality) {
                ForEach(Quality.allCases) { q in Text(q.rawValue).tag(q) }
            }
            Picker("编码偏好", selection: $state.codecPreference) {
                ForEach(CodecPreference.allCases) { c in Text(c.title).tag(c) }
            }
            Toggle("自动收集剪贴板中的链接", isOn: Binding(get: { state.clipboardWatchEnabled }, set: state.setClipboardWatch))
        }.disabled(state.isDownloading)
        Section("视频下载网络") {
            Picker("连接方式", selection: $proxy) {
                ForEach(ProxyChoice.allCases) { m in Text(m.rawValue).tag(m) }
            }.pickerStyle(.segmented)
            if proxy == .manual {
                TextField("HTTP 代理", text: $address)
                if !ProxyChoice.valid(address) { Text("请输入完整地址，如 http://127.0.0.1:7897").foregroundStyle(.orange) }
            }
            if proxy == .auto { Text("国内站点直连，其他站点优先使用可用的本地代理。").font(.callout).foregroundStyle(.secondary) }
        }
    }
    @ViewBuilder private var appearance: some View {
        Section("位置") {
            Picker("悬浮窗", selection: $prefs.mode) {
                ForEach(HUDMode.allCases) { m in Text(m.shortTitle).tag(m) }
            }.pickerStyle(.segmented)
            if prefs.mode == .edge || prefs.mode == .simple {
                Picker("停靠边缘", selection: $prefs.edge) {
                    ForEach(HUDEdge.allCases) { e in Text(e.title).tag(e) }
                }
            }
            Slider(value: $prefs.hoverDelay, in: 0.08...1, step: 0.02) {
                Text("悬停延迟")
            } minimumValueLabel: {
                Text("快")
            } maximumValueLabel: {
                Text(String(format: "%.2f 秒", prefs.hoverDelay)).monospacedDigit()
            }
            Slider(value: $prefs.panelOpacity, in: 0.65...1, step: 0.01) { Text("不透明度") }
            Toggle("全屏时隐藏", isOn: $prefs.hideInFullscreen)
            Toggle("用 ⌃⌥D 呼出面板", isOn: $prefs.globalHotkeyEnabled)
                .onChange(of: prefs.globalHotkeyEnabled) { _, v in GlobalHotkeyManager.shared.setEnabled(v) }
            HStack {
                Button("预览悬浮窗") { hud.expand(activateForTyping: true) }
                Button(hud.isPinned ? "取消固定" : "固定面板") { hud.togglePinned() }
            }
        }
    }
    @ViewBuilder private var about: some View {
        Section {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text("VideoGrab").font(.title3.weight(.semibold))
                    Text("版本 \(UpdateChecker.currentVersion)").foregroundStyle(.secondary)
                }
                Spacer()
                Button(state.checkingUpdate ? "正在检查…" : "检查更新") { state.checkForUpdates() }.disabled(
                    state.checkingUpdate || state.isDownloading)
            }
            if !state.updateMessage.isEmpty { Text(state.updateMessage) }
            switch state.updateFlow {
            case .available(let release):
                Text("新版本 \(release.version)")
                if release.canAutoUpdate {
                    Button("安装并重新启动") { state.startAutoUpdate() }.disabled(state.isDownloading)
                }
                Button("查看发布说明") { state.openReleasePage() }
            case .downloading(let progress):
                ProgressView(value: max(0, progress))
                Button("取消") { state.cancelAutoUpdate() }
            case .installing: Text("正在安装…")
            default: EmptyView()
            }
        }
        Section("下载组件") {
            LabeledContent("yt-dlp · \(state.coreVersion)") {
                Button(state.updatingCore ? "正在更新…" : "更新内核") { state.updateCore() }.disabled(
                    state.updatingCore || state.isDownloading)
            }
            if !state.isDownloading && !state.statusLine.isEmpty { Text(state.statusLine).font(.callout) }
            LabeledContent("Deno") {
                Text(state.denoStatus).lineLimit(1).truncationMode(.middle).help(state.denoStatus)
                Button("安装") { state.installDenoRuntime() }.disabled(state.installingDeno)
            }
            HStack {
                Button(copied ? "已复制" : "复制今日日志") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ActivityLog.report, forType: .string)
                    copied = true
                }
                if let licenses = Bundle.main.resourceURL?.appendingPathComponent("Licenses") {
                    Button("组件许可") { NSWorkspace.shared.open(licenses) }
                }
                Spacer()
                Button("退出 VideoGrab") { NSApplication.shared.terminate(nil) }
            }
        }
        Text("仅下载你有权保存的内容。登录信息和下载记录加密保存在本机。").font(.caption).foregroundStyle(.secondary)
    }
}
