import Foundation

/// 悬浮 HUD 显示模式。
enum HUDMode: String, CaseIterable, Identifiable, Sendable {
    case notch
    case edge
    case simple

    var id: String { rawValue }

    var title: String {
        switch self {
        case .notch:  return "刘海模式"
        case .edge:   return "贴边模式"
        case .simple: return "简约模式"
        }
    }

    var shortTitle: String {
        switch self {
        case .notch:  return "刘海"
        case .edge:   return "贴边"
        case .simple: return "简约"
        }
    }
}

/// 贴边/简约模式的停靠边缘。
enum HUDEdge: String, CaseIterable, Identifiable, Sendable {
    case top
    case left
    case right

    var id: String { rawValue }

    var title: String {
        switch self {
        case .top:   return "顶部"
        case .left:  return "左侧"
        case .right: return "右侧"
        }
    }
}

@MainActor
final class HUDPreferences: ObservableObject {
    static let shared = HUDPreferences()

    private enum Keys {
        static let mode = "VideoGrab.hud.mode"
        static let edge = "VideoGrab.hud.edge"
        static let hoverDelay = "VideoGrab.hud.hoverDelay"
        static let hideInFullscreen = "VideoGrab.hud.hideInFullscreen"
        static let panelOpacity = "VideoGrab.hud.panelOpacity"
        static let globalHotkeyEnabled = "VideoGrab.hud.globalHotkeyEnabled"
    }

    private let defaults: UserDefaults

    @Published var mode: HUDMode {
        didSet { defaults.set(mode.rawValue, forKey: Keys.mode) }
    }

    @Published var edge: HUDEdge {
        didSet { defaults.set(edge.rawValue, forKey: Keys.edge) }
    }

    @Published var hoverDelay: Double {
        didSet {
            let clamped = min(max(hoverDelay, 0.08), 1.0)
            if clamped != hoverDelay {
                hoverDelay = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.hoverDelay)
        }
    }

    @Published var hideInFullscreen: Bool {
        didSet { defaults.set(hideInFullscreen, forKey: Keys.hideInFullscreen) }
    }

    @Published var panelOpacity: Double {
        didSet {
            let clamped = min(max(panelOpacity, 0.65), 1.0)
            if clamped != panelOpacity {
                panelOpacity = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.panelOpacity)
        }
    }

    @Published var globalHotkeyEnabled: Bool {
        didSet { defaults.set(globalHotkeyEnabled, forKey: Keys.globalHotkeyEnabled) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let rawMode = defaults.string(forKey: Keys.mode)
        self.mode = rawMode.flatMap(HUDMode.init(rawValue:)) ?? .notch
        if rawMode == "hidden" {
            // 旧版「仅菜单栏」用户即使关闭了快捷键，也能从刘海进入主窗口。
            defaults.set(HUDMode.notch.rawValue, forKey: Keys.mode)
        }

        if let rawEdge = defaults.string(forKey: Keys.edge), let e = HUDEdge(rawValue: rawEdge) {
            self.edge = e
        } else {
            self.edge = .top
        }

        if defaults.object(forKey: Keys.hoverDelay) != nil {
            self.hoverDelay = min(max(defaults.double(forKey: Keys.hoverDelay), 0.08), 1.0)
        } else {
            self.hoverDelay = 0.18
        }

        self.hideInFullscreen = defaults.object(forKey: Keys.hideInFullscreen) as? Bool ?? true

        if defaults.object(forKey: Keys.panelOpacity) != nil {
            self.panelOpacity = min(max(defaults.double(forKey: Keys.panelOpacity), 0.65), 1.0)
        } else {
            self.panelOpacity = 0.94
        }

        self.globalHotkeyEnabled = defaults.object(forKey: Keys.globalHotkeyEnabled) as? Bool ?? true
    }
}
