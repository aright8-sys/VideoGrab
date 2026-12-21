import SwiftUI
import UniformTypeIdentifiers

struct HUDRootView: View {
    @ObservedObject var state: AppState
    @ObservedObject var prefs: HUDPreferences
    @ObservedObject var controller: HUDPanelController
    @State private var isDropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isNotchAttached: Bool {
        prefs.mode == .notch && controller.isNotchedScreen
    }

    private var containerAlignment: Alignment {
        if prefs.mode == .notch || prefs.edge == .top {
            return .top
        }
        return prefs.edge == .left ? .leading : .trailing
    }

    private var edgePaddingTop: CGFloat {
        (prefs.mode != .notch || !controller.isNotchedScreen) && (prefs.mode == .notch || prefs.edge == .top) ? 6 : 0
    }

    private var edgePaddingSide: CGFloat {
        (prefs.mode == .edge || prefs.mode == .simple) && (prefs.edge == .left || prefs.edge == .right) ? 6 : 0
    }

    private var isNotchIdleInvisible: Bool {
        isNotchAttached && !controller.isExpanded && !state.isDownloading && state.clipboardToast == nil && !isDropTargeted
    }

    var body: some View {
        GeometryReader { canvas in
            let availableWidth = canvas.size.width - edgePaddingSide * 2
            let expandedWidth = min(availableWidth, HUDPanelController.expandedWidth)
            let height = canvas.size.height - edgePaddingTop - (isNotchAttached ? controller.notchTopInset : 0)
            morphingCard(width: max(1, expandedWidth), compact: height < HUDPanelController.maxExpandedHeight)
                .padding(.top, edgePaddingTop)
                .padding(.leading, prefs.edge == .left ? edgePaddingSide : 0)
                .padding(.trailing, prefs.edge == .right ? edgePaddingSide : 0)
                .frame(width: canvas.size.width, height: canvas.size.height, alignment: containerAlignment)
        }
        .coordinateSpace(name: "hudCanvas")
        .onDrop(of: [UTType.url, UTType.plainText, UTType.utf8PlainText], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private func morphingCard(width: CGFloat, compact: Bool) -> some View {
        ZStack(alignment: .top) {
            if controller.isExpanded {
                ExpandedHUDPanelView(
                    state: state,
                    controller: controller,
                    isDropTargeted: isDropTargeted,
                    isNotchAttached: isNotchAttached,
                    compact: compact,
                    width: width
                )
                .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            } else {
                RestingHUDView(
                    state: state,
                    prefs: prefs,
                    controller: controller,
                    isDropTargeted: isDropTargeted
                )
                .transition(.opacity)
            }
        }
        // 展开时完全由内容定高。实测边界只用于 AppKit 命中测试，不再反过来限制布局。
        .frame(
            width: controller.isExpanded ? width : controller.restingSize.width,
            height: controller.isExpanded ? nil : controller.restingSize.height, alignment: .top
        )
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("hudCanvas"))
        } action: { rect in
            controller.updateCardBounds(rect)
        }
        .background { cardBackground }
        .clipShape(cardShape)
        .overlay { cardBorder }
        .environment(\.colorScheme, .dark)
        .shadow(color: controller.isExpanded ? .black.opacity(0.26) : .clear, radius: 12, y: 5)
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.9), value: controller.isExpanded)
        .animation(reduceMotion || controller.isExpanded ? nil : .easeOut(duration: 0.2), value: controller.restingSize)
    }

    private var cardShape: AnyShape {
        if isNotchAttached {
            return AnyShape(UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: controller.isExpanded ? 22 : 14,
                bottomTrailingRadius: controller.isExpanded ? 22 : 14,
                topTrailingRadius: 0,
                style: .continuous
            ))
        }
        let radius: CGFloat = controller.isExpanded ? 18 : 14
        return AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    @ViewBuilder
    private var cardBackground: some View {
        if isNotchIdleInvisible {
            Color.black.opacity(0.02)
        } else if !controller.isExpanded {
            Color.black.opacity(isNotchAttached ? 1.0 : 0.90)
        } else if isNotchAttached {
            LinearGradient(stops: [
                .init(color: .black, location: 0.25),
                .init(color: HUDTheme.obsidian, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        } else {
            Rectangle().fill(.ultraThinMaterial).overlay(HUDTheme.obsidian.opacity(prefs.panelOpacity))
        }
    }

    @ViewBuilder
    private var cardBorder: some View {
        if isDropTargeted && !isNotchIdleInvisible {
            cardShape.stroke(HUDTheme.accent, lineWidth: 1.0)
        } else if controller.isExpanded {
            cardShape.stroke(HUDTheme.hairline, lineWidth: 0.6)
                .mask(alignment: .bottom) {
                    Rectangle().padding(.top, isNotchAttached ? 1 : 0)
                }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.canLoadObject(ofClass: NSURL.self) {
                accepted = true
                _ = provider.loadObject(ofClass: NSURL.self) { obj, _ in
                    guard let url = obj as? URL else { return }
                    Task { @MainActor in
                        if state.ingestDroppedText(url.absoluteString) > 0 {
                            controller.expand(activateForTyping: false)
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    let text: String?
                    if let s = item as? String {
                        text = s
                    } else if let d = item as? Data {
                        text = String(data: d, encoding: .utf8)
                    } else {
                        text = nil
                    }
                    guard let text else { return }
                    Task { @MainActor in
                        if state.ingestDroppedText(text) > 0 {
                            controller.expand(activateForTyping: false)
                        }
                    }
                }
            }
        }
        return accepted
    }
}

// MARK: - 静默态胶囊 / 刘海双翼

struct RestingHUDView: View {
    @ObservedObject var state: AppState
    @ObservedObject var prefs: HUDPreferences
    @ObservedObject var controller: HUDPanelController
    let isDropTargeted: Bool

    private var linkCount: Int { Sites.allURLs(in: state.urlText).count }
    private var isVertical: Bool {
        (prefs.mode == .edge || prefs.mode == .simple) && (prefs.edge == .left || prefs.edge == .right)
    }
    private var isNotchStyle: Bool {
        prefs.mode == .notch && controller.isNotchedScreen
    }

    var body: some View {
        Group {
            if isNotchStyle {
                notchPill
            } else if isVertical {
                verticalPill
            } else {
                horizontalPill
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            controller.expand(activateForTyping: true)
        }
    }

    @ViewBuilder
    private var notchPill: some View {
        let showWings = state.isDownloading || state.clipboardToast != nil || isDropTargeted
        if !showWings {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 0) {
                HStack(spacing: 4) {
                    Spacer(minLength: 0)
                    statusGlyph
                }
                .padding(.trailing, 10)
                .frame(width: 62)

                Color.clear
                    .frame(width: controller.notchWidth)

                HStack(spacing: 4) {
                    notchRightText
                    Spacer(minLength: 0)
                }
                .padding(.leading, 10)
                .frame(width: 62)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var notchRightText: some View {
        if state.isDownloading {
            if state.progress >= 0 {
                Text("\(Int(state.progress * 100))%")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
            } else {
                Text("解析")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
            }
        } else if isDropTargeted {
            Text("松手")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white)
        } else if state.clipboardToast != nil {
            Text("已捕获")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
        }
    }

    private var horizontalPill: some View {
        HStack(spacing: 7) {
            statusGlyph

            if state.isDownloading {
                if state.progress >= 0 {
                    Text("\(Int(state.progress * 100))%")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                }
                if !state.downloadSpeed.isEmpty {
                    Text(state.downloadSpeed)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                } else {
                    Text("下载中")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
            } else if let toast = state.clipboardToast {
                Text(toast)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
            } else if linkCount > 0 {
                Text("\(linkCount) 项待下载")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            } else if prefs.mode != .simple {
                Text("VideoGrab")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var verticalPill: some View {
        VStack(spacing: 5) {
            statusGlyph
            if state.isDownloading, state.progress >= 0 {
                Text("\(Int(state.progress * 100))%")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
            } else if linkCount > 0 {
                Text("\(linkCount)")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var statusGlyph: some View {
        if state.isDownloading {
            if state.progress >= 0 {
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.16), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: max(0.06, state.progress))
                        .stroke(HUDTheme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 13, height: 13)
            } else {
                ProgressView()
                    .controlSize(.mini)
                    .tint(.white)
            }
        } else if state.clipboardToast != nil {
            Circle()
                .fill(HUDTheme.accent)
                .frame(width: 7, height: 7)
        } else {
            Circle()
                .fill(Color.white.opacity(linkCount > 0 ? 0.85 : 0.4))
                .frame(width: 6, height: 6)
        }
    }
}
