import AppKit
import CoreGraphics

/// HUD 位置与刘海尺寸计算工具（纯计算部分可脱离屏幕直接单元测试）。
enum HUDGeometry {
    struct ScreenMetrics: Equatable, Sendable {
        let frame: CGRect
        let visibleFrame: CGRect
        let safeAreaTop: CGFloat
        let notchWidth: CGFloat
    }

    static func metrics(for screen: NSScreen) -> ScreenMetrics {
        let safeTop = screen.safeAreaInsets.top
        var notchWidth: CGFloat = 0
        if safeTop > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            notchWidth = max(120, right.minX - left.maxX)
        }
        return ScreenMetrics(
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaTop: safeTop,
            notchWidth: notchWidth
        )
    }

    static func hasNotch(_ metrics: ScreenMetrics) -> Bool {
        metrics.safeAreaTop > 0 && metrics.notchWidth > 0
    }

    static func restingSize(mode: HUDMode,
                            edge: HUDEdge,
                            metrics: ScreenMetrics,
                            isActive: Bool,
                            hasToast: Bool) -> CGSize {
        let busy = isActive || hasToast
        switch mode {
        case .notch:
            if hasNotch(metrics) {
                if busy {
                    let wing: CGFloat = 62
                    return CGSize(width: metrics.notchWidth + wing * 2, height: metrics.safeAreaTop)
                } else {
                    return CGSize(width: metrics.notchWidth, height: metrics.safeAreaTop)
                }
            } else {
                return CGSize(width: busy ? 230 : 148, height: 30)
            }
        case .edge:
            if edge == .top {
                return CGSize(width: busy ? 230 : 148, height: 30)
            } else {
                return CGSize(width: busy ? 44 : 34, height: busy ? 136 : 92)
            }
        case .simple:
            if edge == .top {
                return CGSize(width: busy ? 180 : 108, height: 26)
            } else {
                return CGSize(width: 30, height: busy ? 104 : 72)
            }
        }
    }

    static func restingFrame(mode: HUDMode,
                             edge: HUDEdge,
                             metrics: ScreenMetrics,
                             isActive: Bool,
                             hasToast: Bool) -> CGRect {
        let size = restingSize(mode: mode, edge: edge, metrics: metrics, isActive: isActive, hasToast: hasToast)

        switch mode {
        case .notch:
            let x = metrics.frame.midX - size.width / 2
            let y: CGFloat
            if hasNotch(metrics) {
                y = metrics.frame.maxY - size.height
            } else {
                y = metrics.visibleFrame.maxY - size.height - 6
            }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)

        case .edge, .simple:
            switch edge {
            case .top:
                let x = metrics.visibleFrame.midX - size.width / 2
                let y = metrics.visibleFrame.maxY - size.height - 6
                return CGRect(origin: CGPoint(x: x, y: y), size: size)
            case .left:
                let x = metrics.visibleFrame.minX + 6
                let y = metrics.visibleFrame.midY - size.height / 2
                return CGRect(origin: CGPoint(x: x, y: y), size: size)
            case .right:
                let x = metrics.visibleFrame.maxX - size.width - 6
                let y = metrics.visibleFrame.midY - size.height / 2
                return CGRect(origin: CGPoint(x: x, y: y), size: size)
            }
        }
    }

    static func expandedFrame(mode: HUDMode,
                              edge: HUDEdge,
                              metrics: ScreenMetrics,
                              panelSize: CGSize) -> CGRect {
        let bounds = metrics.visibleFrame.insetBy(dx: 8, dy: 8)
        let width = min(panelSize.width, max(260, bounds.width))

        if mode == .notch && hasNotch(metrics) {
            let totalHeight = min(panelSize.height + metrics.safeAreaTop, max(280, metrics.frame.height - 24))
            var x = metrics.frame.midX - width / 2
            x = min(max(x, bounds.minX), max(bounds.minX, bounds.maxX - width))
            let y = metrics.frame.maxY - totalHeight
            return CGRect(x: x, y: y, width: width, height: totalHeight)
        }

        let height = min(panelSize.height, max(260, bounds.height))
        var x: CGFloat
        var y: CGFloat

        if mode == .notch || edge == .top {
            x = metrics.frame.midX - width / 2
            y = metrics.visibleFrame.maxY - 6 - height
        } else if edge == .left {
            x = metrics.visibleFrame.minX + 6
            y = metrics.visibleFrame.midY - height / 2
        } else {
            x = metrics.visibleFrame.maxX - width - 6
            y = metrics.visibleFrame.midY - height / 2
        }

        // 钳制到可见区域内，防止在较小屏幕上裁切
        x = min(max(x, bounds.minX), max(bounds.minX, bounds.maxX - width))
        y = min(max(y, bounds.minY), max(bounds.minY, bounds.maxY - height))

        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func screenFrame(for card: CGRect, in canvas: CGRect) -> CGRect {
        CGRect(x: canvas.minX + card.minX, y: canvas.maxY - card.maxY, width: card.width, height: card.height)
    }

    static func hoverContainmentRect(panelFrame: CGRect, restingFrame: CGRect) -> CGRect {
        let combined = restingFrame == .zero ? panelFrame : panelFrame.union(restingFrame)
        return combined.insetBy(dx: -8, dy: -8)
    }

    /// 透明固定画布尺寸：预留展开后的最大空间与阴影边距，展开/收起只做 SwiftUI GPU 形变，不再频繁 resize NSWindow。
    static func canvasFrame(mode: HUDMode,
                            edge: HUDEdge,
                            metrics: ScreenMetrics,
                            maxSize: CGSize,
                            shadowPad: CGFloat = 24) -> CGRect {
        if mode == .notch && hasNotch(metrics) {
            let width = min(maxSize.width + shadowPad * 2, metrics.visibleFrame.width)
            let height = min(maxSize.height + metrics.safeAreaTop + shadowPad, max(280, metrics.frame.height - 12))
            var x = metrics.frame.midX - width / 2
            x = min(max(x, metrics.frame.minX), max(metrics.frame.minX, metrics.frame.maxX - width))
            let y = metrics.frame.maxY - height
            return CGRect(x: x, y: y, width: width, height: height)
        }

        if mode == .notch || edge == .top {
            let width = min(maxSize.width + shadowPad * 2, metrics.visibleFrame.width)
            let height = min(maxSize.height + shadowPad, metrics.visibleFrame.height)
            var x = metrics.visibleFrame.midX - width / 2
            x = min(max(x, metrics.visibleFrame.minX), max(metrics.visibleFrame.minX, metrics.visibleFrame.maxX - width))
            let y = metrics.visibleFrame.maxY - height
            return CGRect(x: x, y: y, width: width, height: height)
        }

        let width = min(maxSize.width + shadowPad, metrics.visibleFrame.width)
        let height = min(maxSize.height + shadowPad * 2, metrics.visibleFrame.height)
        var y = metrics.visibleFrame.midY - height / 2
        y = min(max(y, metrics.visibleFrame.minY), max(metrics.visibleFrame.minY, metrics.visibleFrame.maxY - height))

        let x = edge == .left ? metrics.visibleFrame.minX : (metrics.visibleFrame.maxX - width)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// 检测给定屏幕上是否有其它应用处于全屏覆盖状态（无需录屏权限）。
    static func isAnyOtherAppFullscreen(on screen: NSScreen,
                                        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let quartzTop = primaryHeight - (screen.frame.origin.y + screen.frame.height)
        let screenQuartz = CGRect(x: screen.frame.origin.x, y: quartzTop, width: screen.frame.width, height: screen.frame.height)
        let screenArea = screenQuartz.width * screenQuartz.height
        guard screenArea > 0 else { return false }

        let systemOwners: Set<String> = ["Dock", "Window Server", "Control Center", "NotificationCenter"]
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID else { continue }
            if let owner = info[kCGWindowOwnerName as String] as? String, systemOwners.contains(owner) {
                continue
            }
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let winRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }
            let overlap = screenQuartz.intersection(winRect)
            if !overlap.isNull, (overlap.width * overlap.height) >= screenArea * 0.98 {
                return true
            }
        }
        return false
    }
}
