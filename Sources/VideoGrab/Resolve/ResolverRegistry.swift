import Foundation

/// 专用站点解析结果：由 `ResolverRegistry` 统一产出，交由下载层分发执行。
enum ResolveResult: Equatable, Sendable {
    case direct(url: String, title: String, referer: String?, headers: [String: String] = [:], forceDirectConnection: Bool = false)
    case ytdlp(url: String, headers: [String: String] = [:])
    case unsupported(reason: String)
}

/// 传给站点解析器的上下文参数。
struct ResolveContext: Sendable {
    let quality: Quality
    let proxyURL: String?
    var selectedFormat: MediaFormat? = nil
}

/// 站点专用解析器协议：后续新增抖音/小红书/B站等专用解析时，统一实现此协议并注册到 `ResolverRegistry`。
protocol SiteResolver: Sendable {
    var displayName: String { get }
    var hosts: [String] { get }
    func canHandle(_ url: URL) -> Bool
    func resolve(_ url: URL, context: ResolveContext) async throws -> ResolveResult
}

extension SiteResolver {
    func canHandle(_ url: URL) -> Bool {
        guard let host = url.host else { return false }
        return Sites.matches(host, hosts)
    }
}

struct WechatChannelsSiteResolver: SiteResolver {
    let displayName = "视频号"
    let hosts = Sites.wechatChannelsHosts

    func resolve(_ url: URL, context: ResolveContext) async throws -> ResolveResult {
        await withCheckedContinuation { continuation in
            WechatChannelsResolver.resolve(url: url.absoluteString) { result in
                let base = "VideoGrab 不支持下载视频号。"
                switch result {
                case .success(let r):
                    let t = r.title.count > 40 ? String(r.title.prefix(40)) + "…" : r.title
                    let who = r.author.isEmpty ? "" : "（\(r.author)）"
                    continuation.resume(returning: .unsupported(reason: "已识别视频号视频《\(t)》\(who)。\n" + base))
                case .failure(let err):
                    continuation.resume(returning: .unsupported(reason: base + "\n（\(err.localizedDescription)）"))
                }
            }
        }
    }
}

struct XinpianchangSiteResolver: SiteResolver {
    let displayName = "新片场"
    let hosts = Sites.xinpianchangHosts

    func resolve(_ url: URL, context: ResolveContext) async throws -> ResolveResult {
        try await withCheckedThrowingContinuation { continuation in
            XinpianchangResolver.resolve(url: url.absoluteString,
                                         quality: context.quality,
                                         selectedFormat: context.selectedFormat) { result in
                switch result {
                case .success(let r):
                    continuation.resume(returning: .direct(
                        url: r.mp4,
                        title: r.title,
                        referer: r.referer,
                        headers: ["User-Agent": r.userAgent],
                        forceDirectConnection: true
                    ))
                case .failure(let err):
                    continuation.resume(throwing: err)
                }
            }
        }
    }
}

struct VimeoSiteResolver: SiteResolver {
    let displayName = "Vimeo"
    let hosts = Sites.vimeoHosts

    func resolve(_ url: URL, context: ResolveContext) async throws -> ResolveResult {
        .unsupported(reason: "Vimeo 视频现受 DRM 加密保护，暂不支持下载。")
    }
}

struct PinterestSiteResolver: SiteResolver {
    let displayName = "Pinterest"
    let hosts = Sites.pinterestHosts

    func resolve(_ url: URL, context: ResolveContext) async throws -> ResolveResult {
        try await withCheckedThrowingContinuation { continuation in
            PinterestResolver.resolve(url: url.absoluteString) { outcome in
                switch outcome {
                case .failure(let err):
                    continuation.resume(throwing: err)
                case .success(let pin):
                    switch pin {
                    case .native:
                        continuation.resume(returning: .ytdlp(url: url.absoluteString))
                    case .vimeo:
                        continuation.resume(returning: .unsupported(
                            reason: "该 Pinterest 视频实际是 Vimeo 外链；Vimeo 视频现受 DRM 加密保护，暂不支持下载。"
                        ))
                    }
                }
            }
        }
    }
}

/// 站点解析注册表：按注册顺序匹配首个能处理该 URL 的专用解析器。
final class ResolverRegistry: Sendable {
    static let shared = ResolverRegistry(resolvers: [
        WechatChannelsSiteResolver(),
        XinpianchangSiteResolver(),
        VimeoSiteResolver(),
        PinterestSiteResolver(),
    ])

    private let resolvers: [any SiteResolver]

    init(resolvers: [any SiteResolver]) {
        self.resolvers = resolvers
    }

    func resolver(for url: URL) -> (any SiteResolver)? {
        resolvers.first { $0.canHandle(url) }
    }

    func resolve(_ url: URL, context: ResolveContext) async throws -> ResolveResult? {
        guard let matched = resolver(for: url) else { return nil }
        return try await matched.resolve(url, context: context)
    }
}
