import Foundation

/// 下载/解析失败的语义分类。
enum DownloadFailureCategory: String, Equatable, Sendable {
    case needsLogin
    case needsProxy
    case geoRestricted
    case drmProtected
    case rateLimited
    case extractionFailed
}

/// 失败后可一键触发的修复动作。
enum ErrorAction: String, Equatable, Sendable {
    case retry
    case enableChromeAndRetry
    case updateCore
    case installDeno
    case openSettings
    case openAccounts
    case openFullDiskAccess

    var buttonTitle: String {
        switch self {
        case .retry:                return "重试"
        case .enableChromeAndRetry: return "读取 Chrome 并重试"
        case .updateCore:           return "更新内核"
        case .installDeno:          return "安装 Deno"
        case .openSettings:         return "打开设置"
        case .openAccounts:         return "账号设置"
        case .openFullDiskAccess:   return "去开启权限"
        }
    }

    func activeButtonTitle(updatingCore: Bool, installingDeno: Bool) -> String {
        switch self {
        case .updateCore where updatingCore:     return "正在更新内核…"
        case .installDeno where installingDeno:  return "正在安装 Deno…"
        default:                                 return buttonTitle
        }
    }
}

/// 结构化可读错误：面向普通用户展示“为什么失败 + 下一步怎么点”。
struct ClassifiedError: Equatable, Sendable {
    let category: DownloadFailureCategory
    let title: String
    let suggestion: String
    let rawDetail: String
    let primaryAction: ErrorAction?
    let secondaryAction: ErrorAction?
    let tertiaryAction: ErrorAction?

    init(
        category: DownloadFailureCategory,
        title: String,
        suggestion: String,
        rawDetail: String,
        primaryAction: ErrorAction?,
        secondaryAction: ErrorAction?,
        tertiaryAction: ErrorAction? = nil
    ) {
        self.category = category
        self.title = title
        self.suggestion = suggestion
        self.rawDetail = rawDetail
        self.primaryAction = primaryAction
        self.secondaryAction = secondaryAction
        self.tertiaryAction = tertiaryAction
    }
}

enum DownloadErrorClassifier {
    static func classify(
        _ rawMessage: String,
        chromeFallbackEnabled: Bool = UserDefaults.standard.bool(forKey: "VideoGrab.chromeFallback")
    ) -> ClassifiedError {
        let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        if lower.contains("新片场") && (lower.contains("403") || lower.contains("429")) {
            return ClassifiedError(
                category: .rateLimited,
                title: "新片场暂未允许读取视频",
                suggestion: "请先确认作品在新片场可公开播放，稍后再试。",
                rawDetail: trimmed, primaryAction: .retry, secondaryAction: nil
            )
        }

        // 1. DRM 加密保护（不可绕过，不提供越权按钮）
        if containsAny(lower, ["drm", "widevine", "fairplay", "受 drm", "暂不支持下载"]) {
            return ClassifiedError(
                category: .drmProtected,
                title: "内容受版权保护（DRM）",
                suggestion: "该视频流启用了数字版权加密，无法直接下载。",
                rawDetail: trimmed,
                primaryAction: nil,
                secondaryAction: nil
            )
        }

        // 2. YouTube JS / nsig 挑战（需要 Deno 运行时或新版 yt-dlp）
        if containsAny(lower, ["nsig", "js challenge", "deno", "ejs", "signature extraction failed"]) {
            return ClassifiedError(
                category: .rateLimited,
                title: "需要 JS 运行时（Deno）",
                suggestion: "站点更新了签名挑战，建议先一键安装锁定版 Deno 并更新 yt-dlp 内核。",
                rawDetail: trimmed,
                primaryAction: .installDeno,
                secondaryAction: .updateCore
            )
        }

        // 3. 需要本地代理或网络超时
        if containsAny(lower, [
            "需要本地代理", "timed out", "could not connect", "failed to resolve",
            "proxy", "connection reset", "eof occurred", "nodename nor servname"
        ]) {
            return ClassifiedError(
                category: .needsProxy,
                title: "网络连接或代理异常",
                suggestion: "国外站点请确认本地代理（7897/7890）已开启且可用，国内站点请勿走代理。",
                rawDetail: trimmed,
                primaryAction: .retry,
                secondaryAction: .openSettings
            )
        }

        // 4. 地区 / 版权限制
        if containsAny(lower, [
            "not available in your country", "geo-restricted", "geo restricted",
            "region", "地区限制", "版权限制", "not made this video available"
        ]) {
            return ClassifiedError(
                category: .geoRestricted,
                title: "地区或版权受限",
                suggestion: "当前出口节点所在地区无法播放该内容，请切换代理节点后重试。",
                rawDetail: trimmed,
                primaryAction: .retry,
                secondaryAction: .openSettings
            )
        }

        // 4.5. Chrome Cookie / 钥匙串 / App 数据权限异常
        if containsAny(lower, [
            "find-generic-password failed", "cannot decrypt v10 cookies",
            "failed to decrypt cookie", "chrome keychain access failed"
        ]) {
            return ClassifiedError(
                category: .needsLogin,
                title: "未能读取 Chrome 钥匙串授权",
                suggestion: "请在弹出的钥匙串窗口输入开机密码并点「始终允许」后重试；也可在账号设置中单独登录。",
                rawDetail: trimmed,
                primaryAction: .retry,
                secondaryAction: .openAccounts
            )
        }
        if lower.contains("chrome data access denied")
            || (containsAny(lower, ["could not find chrome cookies database", "operation not permitted"])
                && containsAny(lower, ["chrome", "cookies", "google/chrome"])) {
            return ClassifiedError(
                category: .needsLogin,
                title: "需要开启「完全磁盘访问权限」才能读 Chrome",
                suggestion: "macOS 保护了 Chrome 登录数据且不会自动弹窗（钥匙串授权不含此项）。请点「去开启权限」，在列表中打开 VideoGrab（若已有旧版记录，请选中后点「-」移除再点「+」重新添加），完成后点「重试」；也可点「账号设置」在独立窗口登录。",
                rawDetail: trimmed,
                primaryAction: .openFullDiskAccess,
                secondaryAction: .retry,
                tertiaryAction: .openAccounts
            )
        }

        // 5. 需要登录 / Cookie / 401
        if containsAny(lower, [
            "sign in", "login", "login_required", "cookies", "401", "unauthorized",
            "not a bot", "confirm you’re not a bot", "confirm you're not a bot",
            "members-only", "需要登录", "大会员", "仅限会员"
        ]) {
            if !chromeFallbackEnabled {
                return ClassifiedError(
                    category: .needsLogin,
                    title: "需要登录态或 Cookie",
                    suggestion: "若已在 Chrome 登录该网站，点「读取 Chrome 并重试」（首次需在系统弹窗点允许）；也可在账号设置中登录。",
                    rawDetail: trimmed,
                    primaryAction: .enableChromeAndRetry,
                    secondaryAction: .openAccounts
                )
            }
            return ClassifiedError(
                category: .needsLogin,
                title: "需要登录态或 Cookie",
                suggestion: "已尝试读取 Chrome 但未检测到有效登录，请确认已在 Chrome 登录该网站后重试，或在账号设置中登录。",
                rawDetail: trimmed,
                primaryAction: .retry,
                secondaryAction: .openAccounts
            )
        }

        // 6. 403 / 429 限流或网站改版风控
        if containsAny(lower, ["http error 403", "http error 429", "403", "429", "too many requests", "forbidden", "风控"]) {
            return ClassifiedError(
                category: .rateLimited,
                title: "请求被拦截或触发限流（403 / 429）",
                suggestion: "站点可能临时限制了请求或已改版，建议先更新内核或稍后再试。",
                rawDetail: trimmed,
                primaryAction: .updateCore,
                secondaryAction: .retry
            )
        }

        // 7. 通用解析失败
        return ClassifiedError(
            category: .extractionFailed,
            title: "链接解析失败",
            suggestion: "请确认链接完整且未失效；若是网站刚改版，可先尝试更新下载内核。",
            rawDetail: trimmed,
            primaryAction: .updateCore,
            secondaryAction: .retry
        )
    }

    private static func containsAny(_ text: String, _ keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }
}
