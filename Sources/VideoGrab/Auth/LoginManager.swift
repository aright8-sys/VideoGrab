import CoreImage.CIFilterBuiltins
import CryptoKit
import SwiftUI
import WebKit

struct TVClient: Codable {
    var key = ""
    var secret = ""
    func request(_ path: String, fields: [String: String]) throws -> URLRequest {
        guard !key.isEmpty, !secret.isEmpty else { throw VaultError.invalid }
        var form = fields
        form["appkey"] = key
        form["ts"] = String(Int(Date().timeIntervalSince1970))
        var components = URLComponents()
        components.queryItems = form.keys.sorted().map { URLQueryItem(name: $0, value: form[$0]) }
        let text = (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        let signature = Insecure.MD5.hash(data: Data((text + secret).utf8)).map { String(format: "%02x", $0) }
            .joined()
        var r = URLRequest(url: URL(string: "https://passport.bilibili.com/" + path)!, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data((text + "&sign=" + signature).utf8)
        return r
    }
}

@MainActor final class LoginManager: ObservableObject {
    static let shared = LoginManager()
    @Published var message = ""
    @Published var profile = ""
    @Published var qr: NSImage?
    @Published var scanning = false
    @Published var connected = Set(LoginSite.allCases.filter(\.stored))
    private var polling: Task<Void, Never>?
    private var renewal: Task<Void, Never>?
    private let passport = "https://passport.bilibili.com/x/passport-login/web/qrcode/"
    private typealias JSON = [String: Any]

    private func json(_ request: URLRequest, session: URLSession) async throws -> JSON {
        let (data, resp) = try await session.data(for: request)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
            let obj = try JSONSerialization.jsonObject(with: data) as? JSON
        else { throw VaultError.invalid }
        return obj
    }
    func stop() {
        if scanning { message = "" }
        polling?.cancel()
        polling = nil
        qr = nil
        scanning = false
    }
    func logout(_ site: LoginSite) {
        if site == .bili {
            renewal?.cancel()
            stop()
        }
        do {
            try site.clear()
            connected.remove(site)
            if site == .bili { profile = "" }
            message = "已移除本机登录信息"
        } catch { message = "移除失败，请检查文件权限。" }
    }
    func save(_ record: LoginRecord, site: LoginSite) throws {
        try site.save(record)
        connected.insert(site)
        message = "已保存 \(site.title) 登录信息"
        if site == .bili { renewIfNeeded() }
    }
    func importFile(_ url: URL, site: LoginSite, remove: Bool) {
        do {
            let raw = try String(contentsOf: url, encoding: .utf8)
            let record = LoginRecord(text: try LoginRecord.parse(raw, site: site))
            try save(record, site: site)
            if remove {
                guard try site.read()?.text == record.text else { throw VaultError.invalid }
                do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch {
                    message = "已导入，原文件未能移到废纸篓。"
                }
            }
        } catch { message = "导入失败，请检查网站、文件格式和有效期。原文件已保留。" }
    }
    func begin(tv: TVClient?) {
        stop()
        scanning = true
        message = "正在获取二维码…"
        polling = Task { [weak self] in
            guard let self else { return }
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            do {
                let request =
                    try tv?.request("x/passport-tv-login/qrcode/auth_code", fields: ["local_id": "0"])
                    ?? URLRequest(url: URL(string: passport + "generate")!)
                let response = try await json(request, session: session)
                try Task.checkCancellation()
                guard let data = response["data"] as? JSON, let url = data["url"] as? String,
                    URL(string: url)?.scheme == "https",
                    Sites.matches(URL(string: url)?.host ?? "", ["bilibili.com"]),
                    let key = data[tv == nil ? "qrcode_key" : "auth_code"] as? String
                else { throw VaultError.invalid }
                let filter = CIFilter.qrCodeGenerator()
                filter.message = Data(url.utf8)
                guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)) else {
                    throw VaultError.invalid
                }
                let rep = NSCIImageRep(ciImage: output)
                qr = NSImage(size: rep.size)
                qr?.addRepresentation(rep)
                message = "请使用哔哩哔哩 App 扫码"
                for _ in 0..<90 {
                    try await Task.sleep(for: .seconds(2))
                    let req =
                        try tv?.request(
                            "x/passport-tv-login/qrcode/poll", fields: ["local_id": "0", "auth_code": key])
                        ?? URLRequest(url: URL(string: passport + "poll?qrcode_key=" + key)!)
                    let result = try await json(req, session: session)
                    try Task.checkCancellation()
                    let payload = result["data"] as? JSON ?? [:]
                    let code = (tv == nil ? payload : result)["code"] as? Int
                    switch code {
                    case 86101, 86039: continue
                    case 86090:
                        message = "已扫码，请在手机上确认"
                        continue
                    case 0:
                        var record: LoginRecord
                        if let tv {
                            record = try Self.tvRecord(payload, client: tv)
                        } else {
                            let cookies = session.configuration.httpCookieStorage?.cookies ?? []
                            guard cookies.contains(where: { $0.name == "SESSDATA" }) else {
                                throw VaultError.invalid
                            }
                            record = LoginRecord(
                                text: try LoginRecord.export(cookies, site: .bili),
                                refresh: payload["refresh_token"] as? String)
                        }
                        try save(record, site: .bili)
                        scanning = false
                        qr = nil
                        return
                    default: throw VaultError.expired
                    }
                }
                throw VaultError.expired
            } catch {
                guard !Task.isCancelled else { return }
                scanning = false
                qr = nil
                message = "扫码未完成，请刷新二维码或使用网页登录。"
            }
        }
    }

    private static func tvRecord(_ data: JSON, client: TVClient) throws -> LoginRecord {
        guard let info = data["cookie_info"] as? JSON, let jar = info["cookies"] as? [JSON],
            let token = data["token_info"] as? JSON, let access = token["access_token"] as? String
        else { throw VaultError.invalid }
        let rows = jar.compactMap { cookie -> String? in
            guard let name = cookie["name"] as? String, let value = cookie["value"] as? String else { return nil }
            return ".bilibili.com\tTRUE\t/\tTRUE\t\(cookie["expires"] as? Int ?? 0)\t\(name)\t\(value)"
        }
        return LoginRecord(
            text: try LoginRecord.parse(rows.joined(separator: "\n"), site: .bili),
            refresh: token["refresh_token"] as? String, access: access,
            expires: Date().addingTimeInterval(token["expires_in"] as? Double ?? 0), client: client)
    }

    static func membership(_ info: [String:Any]) -> String {
        let vip = info["vip"] as? [String:Any]
        let status = info["vipStatus"] as? Int ?? vip?["status"] as? Int
        let type = info["vipType"] as? Int ?? vip?["type"] as? Int ?? 0
        guard let status else { return "会员状态未知" }
        guard status == 1 else {
            let due = info["vipDueDate"] as? Double ?? vip?["due_date"] as? Double ?? 0
            if type > 0, due > 0, due <= Date().timeIntervalSince1970 * 1000 { return "大会员已过期" }
            return "普通用户"
        }
        return type == 2 ? "年度大会员" : "大会员"
    }

    func renewIfNeeded() {
        renewal?.cancel()
        guard LoginSite.bili.stored else { return }
        renewal = Task {
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            do {
                guard var record = try LoginSite.bili.read() else { return }
                if let refresh = record.refresh, let client = record.client,
                    let access = record.access, (record.expires?.timeIntervalSinceNow ?? 0) < 3 * 86400
                {
                    let req = try client.request(
                        "x/passport-login/oauth2/refresh_token",
                        fields: ["access_token": access, "refresh_token": refresh])
                    let result = try await json(req, session: session)
                    try Task.checkCancellation()
                    record = try Self.tvRecord(result["data"] as? JSON ?? [:], client: client)
                    try LoginSite.bili.save(record)
                } else if record.access == nil, let refresh = record.refresh,
                    Date().timeIntervalSince(record.refreshed) > 86400
                {
                    // Let the first-party website perform its own session rotation.
                    let web = SiteBrowser.make()
                    for cookie in record.cookies {
                        await web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
                    }
                    let origin = "https://www.bilibili.com"
                    let literal = String(decoding: try JSONEncoder().encode(refresh), as: UTF8.self)
                    let script =
                        "if (location.origin === '\(origin)') localStorage.setItem('ac_time_value',\(literal));"
                    web.configuration.userContentController.addUserScript(
                        WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
                    web.load(URLRequest(url: LoginSite.bili.page))
                    defer { web.stopLoading() }
                    try await Task.sleep(for: .seconds(9))
                    let js = "location.origin === '\(origin)' ? localStorage.getItem('ac_time_value') : null"
                    if let token = try? await web.evaluateJavaScript(js) as? String, !token.isEmpty {
                        let cookies = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
                        try Task.checkCancellation()
                        if cookies.contains(where: { $0.name == "SESSDATA" }) {
                            record = LoginRecord(text: try LoginRecord.export(cookies, site: .bili), refresh: token)
                            try LoginSite.bili.save(record)
                        }
                    }
                }
                for c in record.cookies { session.configuration.httpCookieStorage?.setCookie(c) }
                let resp = try await json(
                    URLRequest(url: URL(string: "https://api.bilibili.com/x/web-interface/nav")!), session: session)
                try Task.checkCancellation()
                guard let info = resp["data"] as? JSON, let name = info["uname"] as? String else {
                    throw VaultError.expired
                }
                profile = name + " · " + Self.membership(info)
            } catch { if !Task.isCancelled { profile = "未能验证登录，请检查网络或重新扫码" } }
        }
    }
}

struct SiteBrowser: NSViewRepresentable {
    let web: WKWebView
    static func make() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        return view
    }
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
