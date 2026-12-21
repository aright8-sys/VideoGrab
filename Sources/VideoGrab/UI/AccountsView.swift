import SwiftUI
import WebKit

struct AccountsView: View {
    @ObservedObject var login = LoginManager.shared
    @State private var browser: LoginSite?
    @State private var web: WKWebView?
    @State private var showQR = false
    @State private var tv = TVClient()
    @State private var tvMode = false
    @AppStorage("VideoGrab.chromeFallback") private var fallback = false
    @AppStorage("VideoGrab.trashImport") private var remove = false

    var body: some View {
        Section("网站登录") {
            ForEach(LoginSite.allCases) { site in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(site.title)
                        if site == .bili && !login.profile.isEmpty {
                            Text(login.profile).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if login.connected.contains(site) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("登录信息已保存")
                    }
                    if site == .bili {
                        Button("扫码") {
                            tvMode = false
                            showQR = true
                            login.begin(tv: nil)
                        }
                    }
                    Menu("登录方式") {
                        Button("在独立窗口登录") {
                            let view = SiteBrowser.make()
                            web = view
                            view.load(URLRequest(url: site.page))
                            browser = site
                        }
                        Button("导入 cookies.txt…") {
                            let panel = NSOpenPanel()
                            panel.message = "仅导入 \(site.title) 的 Cookie"
                            if panel.runModal() == .OK, let url = panel.url {
                                login.importFile(url, site: site, remove: remove)
                            }
                        }
                        if login.connected.contains(site) {
                            Divider()
                            Button("移除登录", role: .destructive) { login.logout(site) }
                        }
                    }.fixedSize()
                }
            }
            if !login.message.isEmpty { Text(login.message).font(.callout).foregroundStyle(.secondary) }
            Toggle("导入成功后将原文件移到废纸篓", isOn: $remove)
            Toggle("没有已保存的登录时，允许从 Chrome 读取", isOn: $fallback)
        }
        .sheet(
            item: $browser,
            onDismiss: {
                web?.stopLoading()
                web = nil
            }
        ) { site in
            VStack(spacing: 12) {
                HStack {
                    Text(site.title).font(.headline)
                    Spacer()
                    Button("取消") { browser = nil }
                    Button("保存登录") {
                        guard let web else { return }
                        Task {
                            let cookies = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
                            do {
                                let text = try LoginRecord.export(cookies, site: site)
                                try login.save(LoginRecord(text: text), site: site)
                                browser = nil
                            } catch { login.message = "未能保存登录，请确认已完成登录。" }
                        }
                    }.keyboardShortcut(.defaultAction)
                }
                if let web { SiteBrowser(web: web) }
                Text(login.message).font(.caption).foregroundStyle(.secondary)
            }.padding(16).frame(width: 720, height: 510)
        }
        .sheet(
            isPresented: $showQR,
            onDismiss: {
                login.stop()
                tv = TVClient()
            }
        ) {
            VStack(spacing: 18) {
                Text("哔哩哔哩").font(.title2.weight(.semibold))
                Picker("方式", selection: $tvMode) {
                    Text("网页扫码").tag(false)
                    Text("电视端").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                    .onChange(of: tvMode) { _, value in
                        login.stop()
                        if value { login.message = "电视端需要已授权的应用密钥" } else { login.begin(tv: nil) }
                    }
                if tvMode && !login.scanning {
                    TextField("App key", text: $tv.key)
                    SecureField("App secret", text: $tv.secret)
                }
                if let qr = login.qr {
                    Image(nsImage: qr).resizable().interpolation(.none).frame(width: 176, height: 176)
                        .padding(14).background(.white, in: RoundedRectangle(cornerRadius: 14))
                } else if login.scanning {
                    ProgressView().frame(height: 176)
                }
                Text(login.message).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("关闭") { showQR = false }
                    Button("获取二维码") { login.begin(tv: tvMode ? tv : nil) }
                        .disabled(tvMode && (tv.key.isEmpty || tv.secret.isEmpty))
                }
            }.padding(28).frame(width: 350)
                .onChange(of: login.scanning) { wasScanning, scanning in
                    if wasScanning && !scanning && login.message.hasPrefix("已保存") { showQR = false }
                }
        }
    }
}
